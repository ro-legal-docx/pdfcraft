//! Explicit document-font discovery. Interface fallbacks never enter this catalogue.
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct FontFile {
    pub path: PathBuf,
    /// The face's number in a font collection (`.ttc`), from 0; `None` for a standalone file.
    pub index: Option<u32>,
    pub family: String,
    pub face: String,
}

/// The standalone program of a font file's face `index` (see
/// [`pdfcraft_fonts::embedding::standalone_face`]). `None` is face 0: a standalone file stays
/// as it is and a collection gives its first face.
pub fn face_bytes(bytes: Vec<u8>, index: Option<u32>) -> Result<Vec<u8>, String> {
    let copied = match pdfcraft_fonts::embedding::standalone_face(&bytes, index.unwrap_or(0))? {
        std::borrow::Cow::Owned(face) => Some(face),
        std::borrow::Cow::Borrowed(_) => None,
    };
    Ok(copied.unwrap_or(bytes))
}

/// Whether the bytes are a font collection (`.ttc`), whose faces are loaded one at a time.
pub fn is_collection(bytes: &[u8]) -> bool {
    pdfcraft_fonts::embedding::collection_len(bytes).is_some()
}

/// Standard font folders; discovery is performed only on request. On macOS this includes the
/// fonts that come with the system (`/System/Library/Fonts` and its `Supplemental` folder,
/// where Times New Roman, Arial, Georgia and Helvetica are). The scan reads the last folder
/// first, so the user's own fonts come before the system's.
pub fn installed_directories() -> Vec<PathBuf> {
    let home = std::env::var_os("HOME").map(PathBuf::from);
    if cfg!(target_os = "macos") {
        let mut dirs = vec![PathBuf::from("/System/Library/Fonts"), PathBuf::from("/Library/Fonts")];
        if let Some(home) = home {
            dirs.push(home.join("Library/Fonts"));
        }
        dirs
    } else if cfg!(windows) {
        let mut dirs = std::env::var_os("WINDIR").map(|p| PathBuf::from(p).join("Fonts")).into_iter().collect::<Vec<_>>();
        if let Some(local) = std::env::var_os("LOCALAPPDATA") {
            dirs.push(PathBuf::from(local).join("Microsoft/Windows/Fonts"));
        }
        dirs
    } else {
        let mut dirs = vec![PathBuf::from("/usr/share/fonts"), PathBuf::from("/usr/local/share/fonts")];
        if let Some(home) = home {
            dirs.extend([home.join(".local/share/fonts"), home.join(".fonts")]);
        }
        dirs
    }
}

/// Bounded scan with resolved roots and no descendant symlinks.
/// Faces whose own embedding permissions allow editable embedding are listed, one entry per
/// face of a collection. The budget holds the macOS system fonts (about 160 MiB of eligible
/// files). The caller controls roots (automation resolves confinement before calling this).
pub fn discover(roots: &[PathBuf]) -> Vec<FontFile> {
    discover_budgeted(roots, 256u64 << 20)
}

/// Bounded scan with resolved roots and no descendant symlinks. `budget` caps the total
/// size of the font files listed: a rejected file (unreadable, not embeddable, a duplicate)
/// does not spend it. Every file read
/// counts against four times the budget, so a folder of unusable fonts cannot stall the scan.
/// Faces whose family name starts with a dot are the system's own interface faces and are
/// never listed.
pub fn discover_budgeted(roots: &[PathBuf], mut budget: u64) -> Vec<FontFile> {
    use std::io::Read;
    // User font directories themselves are often links. Resolve only the explicitly
    // supplied roots; links found below them must not escape an automation read root.
    let mut pending: Vec<_> = roots.iter().take(16).filter_map(|r| r.canonicalize().ok()).map(|r| (r, 0usize)).collect();
    let mut files = Vec::new();
    let mut entries = 0usize;
    let mut read_allowance = budget.saturating_mul(4);
    let mut seen = std::collections::HashSet::new();
    let mut seen_face_content = std::collections::HashSet::new();
    while let Some((path, depth)) = pending.pop() {
        if entries >= 4096 || budget == 0 || read_allowance == 0 {
            break;
        }
        entries += 1;
        let Ok(meta) = std::fs::symlink_metadata(&path) else { continue };
        if meta.file_type().is_symlink() || !seen.insert(path.clone()) {
            continue;
        }
        if meta.is_dir() && depth < 4 {
            if let Ok(children) = std::fs::read_dir(&path) {
                let remaining = 4096usize.saturating_sub(entries.saturating_add(pending.len()));
                // Best effort: unreadable entries are skipped and do not count against the entry allowance.
                let mut sorted_children: Vec<_> = children.filter_map(Result::ok).take(remaining).map(|p| p.path()).collect();
                sorted_children.sort();
                pending.extend(sorted_children.into_iter().rev().map(|p| (p, depth + 1)));
            }
        } else if meta.is_file() && meta.len() <= (16 << 20) && font_extension(&path) {
            if meta.len() > budget || meta.len() > read_allowance {
                continue;
            }
            read_allowance = read_allowance.saturating_sub(meta.len());
            let mut bytes = Vec::new();
            let read = std::fs::File::open(&path).and_then(|f| f.take(meta.len().saturating_add(1)).read_to_end(&mut bytes));
            if read.is_err() || bytes.len() != meta.len() as usize {
                continue;
            }
            let indices: Vec<Option<u32>> = match pdfcraft_fonts::embedding::collection_len(&bytes) {
                None => vec![None],
                Some(faces) => (0..faces.min(pdfcraft_fonts::embedding::MAX_COLLECTION_FACES)).map(Some).collect(),
            };
            let mut listed = false;
            for index in indices {
                let Ok(program) = pdfcraft_fonts::embedding::standalone_face(&bytes, index.unwrap_or(0)) else { continue };
                if pdfcraft_fonts::embedding::validate_document_input(&program).is_err() {
                    continue;
                }
                if let Ok((family, face)) = pdfcraft_fonts::embedding::names(&program)
                    && !family.starts_with('.')
                    && seen_face_content.insert((face.clone(), font_content_key(&program)))
                {
                    listed = true;
                    files.push(FontFile { path: path.clone(), index, family, face });
                }
            }
            if listed {
                budget = budget.saturating_sub(meta.len());
            }
        }
    }
    files.sort_by(|a, b| a.face.cmp(&b.face).then(a.path.cmp(&b.path)).then(a.index.cmp(&b.index)));
    files
}

fn font_content_key(bytes: &[u8]) -> (usize, u64) {
    use std::hash::{DefaultHasher, Hasher};
    let mut h = DefaultHasher::new();
    h.write(bytes);
    (bytes.len(), h.finish())
}
fn font_extension(path: &Path) -> bool {
    path.extension().and_then(std::ffi::OsStr::to_str).is_some_and(|e| ["ttf", "otf", "ttc"].iter().any(|x| e.eq_ignore_ascii_case(x)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn a_linked_font_root_is_scanned_but_descendant_links_are_not() {
        let root = std::env::temp_dir().join(format!("pdfcraft-font-links-{}", std::process::id()));
        let real = root.join("real");
        std::fs::create_dir_all(&real).unwrap();
        let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts/Inter-Regular.ttf");
        std::fs::copy(&source, real.join("regular.ttf")).unwrap();
        let link = root.join("linked");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        std::os::unix::fs::symlink(&real, real.join("cycle")).unwrap();
        std::os::unix::fs::symlink(source.with_file_name("Inter-Medium.ttf"), real.join("escape.ttf")).unwrap();
        let found = discover(&[link]);
        let expected = real.canonicalize().unwrap().join("regular.ttf");
        std::fs::remove_dir_all(&root).unwrap();
        assert_eq!(found.len(), 1);
        assert_eq!(found.first().unwrap().face, "Inter-Regular");
        assert_eq!(found.first().unwrap().path, expected);
    }

    #[test]
    fn discovery_keeps_all_valid_faces_within_its_scan_budget() {
        let root = std::env::temp_dir().join(format!("pdfcraft-font-count-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts/Inter-Regular.ttf");
        let bytes = std::fs::read(source).unwrap();
        for id in 0..501u32 {
            let mut font = bytes.clone();
            // Valid standalone fonts with distinct bytes: an unreferenced trailer
            // does not change their tables or embedding licence.
            font.extend_from_slice(&id.to_le_bytes());
            std::fs::write(root.join(format!("font-{id:03}.ttf")), font).unwrap();
        }
        let found = discover_budgeted(std::slice::from_ref(&root), (bytes.len() as u64 + 4) * 501);
        std::fs::remove_dir_all(&root).unwrap();
        assert_eq!(found.len(), 501, "do not silently discard accepted fonts after sorting");
    }

    #[test]
    fn test_installed_directories() {
        let dirs = installed_directories();
        assert!(!dirs.is_empty());
        if cfg!(target_os = "macos") {
            assert_eq!(dirs.first().unwrap(), Path::new("/System/Library/Fonts"), "system fonts are listed, after the user's");
        }
    }

    /// The font with every family name (name ID 1) starting with a dot, as the system's own
    /// interface faces do (".Keyboard", ".LastResort").
    fn hidden_family(bytes: &[u8]) -> Vec<u8> {
        let mut font = bytes.to_vec();
        let u16_at = |b: &[u8], at: usize| usize::from(u16::from_be_bytes([b[at], b[at + 1]]));
        let tables = u16_at(&font, 4);
        let name = (0..tables)
            .map(|i| 12 + 16 * i)
            .find(|r| &font[*r..*r + 4] == b"name")
            .map(|r| u32::from_be_bytes([font[r + 8], font[r + 9], font[r + 10], font[r + 11]]) as usize)
            .unwrap();
        let storage = name + u16_at(&font, name + 4);
        for i in 0..u16_at(&font, name + 2) {
            let r = name + 6 + 12 * i;
            let (platform, id, len, at) = (u16_at(&font, r), u16_at(&font, r + 6), u16_at(&font, r + 8), storage + u16_at(&font, r + 10));
            if id == 1 && len > 1 {
                if platform == 1 {
                    font[at] = b'.';
                } else {
                    font[at..at + 2].copy_from_slice(&[0, b'.']);
                }
            }
        }
        font
    }

    #[test]
    fn collection_faces_are_listed_one_by_one_and_hidden_interface_faces_never() {
        let root = std::env::temp_dir().join(format!("pdfcraft-font-collection-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let fonts = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts");
        let regular = std::fs::read(fonts.join("Inter-Regular.ttf")).unwrap();
        let medium = std::fs::read(fonts.join("Inter-Medium.ttf")).unwrap();
        let pair = pdfcraft_fonts::embedding::join_collection(&[&regular, &medium]);
        std::fs::write(root.join("Pair.ttc"), &pair).unwrap();
        let hidden = hidden_family(&medium);
        assert!(pdfcraft_fonts::embedding::names(&hidden).unwrap().0.starts_with('.'));
        std::fs::write(root.join("Hidden.ttf"), hidden).unwrap();
        let found = discover(std::slice::from_ref(&root));
        let _ = std::fs::remove_dir_all(&root);
        let listed: Vec<_> = found.iter().map(|f| (f.face.as_str(), f.index, f.path.file_name().unwrap().to_str().unwrap())).collect();
        assert_eq!(listed, [("Inter-Medium", Some(1), "Pair.ttc"), ("Inter-Regular", Some(0), "Pair.ttc")]);

        assert!(is_collection(&pair) && !is_collection(&regular));
        let face = face_bytes(pair.clone(), Some(1)).unwrap();
        assert_eq!(pdfcraft_fonts::embedding::names(&face).unwrap().1, "Inter-Medium");
        assert_eq!(pdfcraft_fonts::embedding::names(&face_bytes(pair.clone(), None).unwrap()).unwrap().1, "Inter-Regular", "face 0 by default");
        assert_eq!(face_bytes(regular.clone(), None).unwrap(), regular, "a standalone file stays as it is");
        assert!(face_bytes(regular, Some(1)).is_err());
        assert!(face_bytes(pair, Some(2)).is_err());
    }

    #[test]
    fn test_font_extension() {
        assert!(font_extension(Path::new("Arial.ttf")));
        assert!(font_extension(Path::new("Noto.otf")));
        assert!(font_extension(Path::new("CUSTOM.TTF")));
        assert!(font_extension(Path::new("ROBOTO.OTF")));
        assert!(font_extension(Path::new("Helvetica.ttc")));
        assert!(font_extension(Path::new("CAMBRIA.TTC")));
        assert!(!font_extension(Path::new("document.pdf")));
        assert!(!font_extension(Path::new("font.woff")));
        assert!(!font_extension(Path::new("font.woff2")));
        assert!(!font_extension(Path::new("no_extension")));
    }

    #[test]
    fn test_font_content_key() {
        let empty = font_content_key(&[]);
        assert_eq!(empty.0, 0);

        let a = font_content_key(b"TrueType font sample data bytes");
        let b = font_content_key(b"TrueType font sample data bytes");
        let c = font_content_key(b"Different font sample data bytes");

        assert_eq!(a, b, "identical bytes must produce identical keys");
        assert_ne!(a, c, "differing bytes must produce distinct keys");
        assert_eq!(a.0, b"TrueType font sample data bytes".len());
    }

    #[test]
    fn test_discover_empty_and_nonexistent_roots() {
        let empty = discover(&[]);
        assert!(empty.is_empty());

        let nonexistent = discover(&[PathBuf::from("Z:\\nonexistent_font_path_xyz_12345")]);
        assert!(nonexistent.is_empty());
    }

    #[test]
    fn test_discover_deduplicates_non_adjacent_same_content() {
        let root = std::env::temp_dir().join(format!("pdfcraft-font-dedup-test-{}", std::process::id()));
        let dir_a = root.join("a");
        let dir_b = root.join("b");
        let dir_c = root.join("c");
        let _ = std::fs::create_dir_all(&dir_a);
        let _ = std::fs::create_dir_all(&dir_b);
        let _ = std::fs::create_dir_all(&dir_c);

        let inter_reg = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts/Inter-Regular.ttf");
        let inter_med = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts/Inter-Medium.ttf");

        if inter_reg.exists() && inter_med.exists() {
            let _ = std::fs::copy(&inter_reg, dir_a.join("FontA.ttf"));
            let _ = std::fs::copy(&inter_med, dir_b.join("FontB.ttf"));
            let _ = std::fs::copy(&inter_reg, dir_c.join("FontC.ttf"));

            let discovered = discover(std::slice::from_ref(&root));
            let _ = std::fs::remove_dir_all(&root);

            assert_eq!(discovered.len(), 2, "identical content in non-adjacent paths is deduplicated");
            let faces: Vec<&str> = discovered.iter().map(|f| f.face.as_str()).collect();
            assert!(faces.contains(&"Inter-Regular"));
            assert!(faces.contains(&"Inter-Medium"));
        } else {
            let _ = std::fs::remove_dir_all(&root);
        }
    }

    #[test]
    fn rejected_fonts_do_not_spend_the_budget_and_the_order_is_deterministic() {
        let root = std::env::temp_dir().join(format!("pdfcraft-font-budget-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();

        let fonts = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts");
        let reg_len = std::fs::metadata(fonts.join("Inter-Regular.ttf")).unwrap().len();
        let med_len = std::fs::metadata(fonts.join("Inter-Medium.ttf")).unwrap().len();

        // An unusable candidate, scanned first (sorted before the real fonts).
        std::fs::write(root.join("00_candidate_invalid.ttf"), vec![0u8; 400_000]).unwrap();
        std::fs::copy(fonts.join("Inter-Regular.ttf"), root.join("01_Inter-Regular.ttf")).unwrap();

        // The budget fits Inter-Regular alone; the rejected file must not use it up first.
        let run1 = discover_budgeted(std::slice::from_ref(&root), reg_len + 10);
        let run2 = discover_budgeted(std::slice::from_ref(&root), reg_len + 10);
        let faces = |run: &[FontFile]| run.iter().map(|f| (f.face.clone(), f.path.clone())).collect::<Vec<_>>();
        assert_eq!(run1.iter().map(|f| f.face.as_str()).collect::<Vec<_>>(), ["Inter-Regular"], "a rejected file spends no budget");
        assert_eq!(faces(&run1), faces(&run2));

        // Accepted fonts do spend it: Inter-Medium no longer fits after Inter-Regular.
        std::fs::copy(fonts.join("Inter-Medium.ttf"), root.join("02_Inter-Medium.ttf")).unwrap();
        let one = discover_budgeted(std::slice::from_ref(&root), reg_len + 10);
        assert_eq!(one.iter().map(|f| f.face.as_str()).collect::<Vec<_>>(), ["Inter-Regular"]);
        let both = discover_budgeted(std::slice::from_ref(&root), reg_len + med_len);
        assert_eq!(both.len(), 2);

        // Reading stops at four times the budget, whatever was rejected.
        for i in 0..4 {
            std::fs::write(root.join(format!("00_unusable_{i}.ttf")), vec![0u8; reg_len as usize]).unwrap();
        }
        let capped = discover_budgeted(std::slice::from_ref(&root), reg_len + 10);
        let _ = std::fs::remove_dir_all(&root);
        assert!(capped.is_empty(), "the read allowance ends the scan before the real fonts");
    }
}
