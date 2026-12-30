//! Sending an RFC 3161 timestamp request to the timestamp server the user chose (PAdES B-T).
//!
//! Nothing is sent unless a server address was given for this signature, and only the request
//! leaves the machine: a digest of the signature value, never the document. The reply is checked
//! by `pdfcraft-sign` (`timestamp::parse_response`) before it goes into the signature.
//!
//! A server that wants a user name and password finds them in the login Keychain: a generic
//! password whose service is [`KEYCHAIN_SERVICE`], whose account is the server address exactly as
//! configured, and whose password is `user:password`. They are sent only over `https://`.

use base64::Engine as _;
use std::io::Read as _;
use std::time::Duration;

/// The Keychain service under which a timestamp server's credentials are kept.
pub const KEYCHAIN_SERVICE: &str = "PdfCraft timestamp server";

/// A timestamp reply is a few kilobytes; anything near this is not one.
const MAX_REPLY: u64 = 1 << 20;

/// `scheme://host[:port]` of `url`, for messages.
fn host(url: &str) -> &str {
    let rest = url.split_once("://").map_or(url, |(_, r)| r);
    rest.split(['/', '?', '#']).next().unwrap_or(rest)
}

/// Check the address before anything is sent.
pub fn check_url(url: &str) -> Result<(), String> {
    let url = url.trim();
    let lower = url.to_ascii_lowercase();
    if !(lower.starts_with("http://") || lower.starts_with("https://")) || host(url).is_empty() {
        return Err(format!("the timestamp server address must start with http:// or https:// ({url})"));
    }
    Ok(())
}

/// The user name and password kept for `url`, if any.
#[cfg(target_os = "macos")]
fn credentials(url: &str) -> Option<(String, String)> {
    let raw = security_framework::passwords::get_generic_password(KEYCHAIN_SERVICE, url).ok()?;
    let text = String::from_utf8(raw).ok()?;
    let (user, password) = text.split_once(':')?;
    Some((user.to_string(), password.to_string()))
}

#[cfg(not(target_os = "macos"))]
fn credentials(_url: &str) -> Option<(String, String)> {
    None
}

/// Post `query` (a DER `TimeStampReq`) to `url` and return the server's DER `TimeStampResp`.
pub fn post(url: &str, query: &[u8]) -> Result<Vec<u8>, String> {
    let url = url.trim();
    check_url(url)?;
    let server = host(url);
    let login = credentials(url);
    if login.is_some() && !url.to_ascii_lowercase().starts_with("https://") {
        return Err(format!("the timestamp server {server} has a password in the Keychain, which is only sent over https://"));
    }
    let tls = ureq::tls::TlsConfig::builder().root_certs(ureq::tls::RootCerts::PlatformVerifier).build();
    let agent = ureq::Agent::config_builder()
        .tls_config(tls)
        .timeout_connect(Some(Duration::from_secs(10)))
        .timeout_global(Some(Duration::from_secs(30)))
        .http_status_as_error(false)
        .max_redirects(0)
        .user_agent("PdfCraft")
        .build()
        .new_agent();
    let mut request = agent.post(url).header("Content-Type", "application/timestamp-query").header("Accept", "application/timestamp-reply");
    if let Some((user, password)) = &login {
        let token = base64::engine::general_purpose::STANDARD.encode(format!("{user}:{password}"));
        request = request.header("Authorization", format!("Basic {token}"));
    }
    let mut response = request.send(query).map_err(|e| format!("the timestamp server {server} couldn't be reached: {e}"))?;
    let status = response.status().as_u16();
    match status {
        200 => {}
        401 | 403 if login.is_none() => {
            return Err(format!(
                "the timestamp server {server} asks for a user name and password (HTTP {status}); keep them in the Keychain under \"{KEYCHAIN_SERVICE}\""
            ));
        }
        401 | 403 => return Err(format!("the timestamp server {server} refused the user name and password in the Keychain (HTTP {status})")),
        _ => return Err(format!("the timestamp server {server} answered HTTP {status}")),
    }
    let mut body = Vec::new();
    response
        .body_mut()
        .with_config()
        .limit(MAX_REPLY)
        .reader()
        .read_to_end(&mut body)
        .map_err(|e| format!("the timestamp server {server} sent an unreadable reply: {e}"))?;
    if body.is_empty() {
        return Err(format!("the timestamp server {server} sent an empty reply"));
    }
    Ok(body)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read as _;

    #[test]
    fn addresses_are_checked_before_anything_is_sent() {
        assert!(check_url("http://timestamp.digicert.com").is_ok());
        assert!(check_url("https://tsa.example.test/tsa").is_ok());
        assert!(check_url("timestamp.digicert.com").is_err());
        assert!(check_url("ftp://x").is_err());
        assert!(check_url("https://").is_err());
        assert_eq!(host("https://tsa.example.test:8443/a?b"), "tsa.example.test:8443");
    }

    /// A one-request HTTP server on loopback: returns its address and the request it read.
    fn serve_once(status: &str, body: &'static [u8]) -> (String, std::thread::JoinHandle<Vec<u8>>) {
        use std::io::Write as _;
        let listener = std::net::TcpListener::bind("127.0.0.1:0").ok();
        let addr = listener.as_ref().and_then(|l| l.local_addr().ok()).map(|a| a.to_string()).unwrap_or_default();
        let status = status.to_string();
        let handle = std::thread::spawn(move || {
            let mut seen = Vec::new();
            let Some((mut stream, _)) = listener.and_then(|l| l.accept().ok()) else { return seen };
            let mut buf = [0u8; 4096];
            // Read the headers, then the body by Content-Length.
            loop {
                let Ok(n) = stream.read(&mut buf) else { break };
                if n == 0 {
                    break;
                }
                seen.extend_from_slice(&buf[..n]);
                let text = String::from_utf8_lossy(&seen).to_string();
                if let Some(end) = text.find("\r\n\r\n") {
                    let len = text[..end]
                        .lines()
                        .find_map(|l| l.to_ascii_lowercase().strip_prefix("content-length:").map(|v| v.trim().parse::<usize>().unwrap_or(0)))
                        .unwrap_or(0);
                    if seen.len() >= end + 4 + len {
                        break;
                    }
                }
            }
            let head = format!("HTTP/1.1 {status}\r\nContent-Type: application/timestamp-reply\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(body);
            seen
        });
        (format!("http://{addr}/tsa"), handle)
    }

    #[test]
    fn the_request_is_posted_as_a_timestamp_query_and_the_reply_returned() {
        let (url, server) = serve_once("200 OK", b"reply");
        let r = post(&url, b"query-bytes");
        let seen = String::from_utf8_lossy(&server.join().unwrap_or_default()).to_ascii_lowercase();
        assert_eq!(r.as_deref().ok(), Some(&b"reply"[..]), "{r:?}");
        assert!(seen.starts_with("post /tsa "), "{seen}");
        assert!(seen.contains("content-type: application/timestamp-query"), "{seen}");
        assert!(seen.ends_with("query-bytes"), "{seen}");
        assert!(!seen.contains("authorization:"), "no credentials are sent unless kept for this address: {seen}");
    }

    #[test]
    fn a_server_that_wants_a_password_says_so() {
        let (url, server) = serve_once("401 Unauthorized", b"");
        let r = post(&url, b"q");
        let _ = server.join();
        assert!(r.as_ref().is_err_and(|e| e.contains("user name and password") && e.contains(KEYCHAIN_SERVICE)), "{r:?}");
    }

    #[test]
    fn an_error_status_is_named() {
        let (url, server) = serve_once("500 Internal Server Error", b"");
        let r = post(&url, b"q");
        let _ = server.join();
        assert!(r.as_ref().is_err_and(|e| e.contains("HTTP 500")), "{r:?}");
    }

    #[test]
    fn a_server_that_cannot_be_reached_is_named() {
        // Port 9 on loopback: nothing listens, the connection is refused at once.
        let r = post("http://127.0.0.1:9/tsa", b"q");
        assert!(r.as_ref().is_err_and(|e| e.contains("127.0.0.1:9")), "{r:?}");
    }
}
