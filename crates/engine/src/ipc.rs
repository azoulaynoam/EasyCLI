use std::io::{BufRead, BufReader, Write};
use std::sync::{Mutex, OnceLock};

use cli_autocomplete_protocol::{CompleteRequest, CompleteResponse};
use thiserror::Error;

use crate::complete::Completer;

#[derive(Error, Debug)]
pub enum IpcError {
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("json error: {0}")]
    Json(#[from] serde_json::Error),
}

pub fn handle_request(completer: &mut Completer, line: &str) -> Result<String, IpcError> {
    let req: CompleteRequest = serde_json::from_str(line)?;
    let resp = completer.complete(&req);
    Ok(serde_json::to_string(&resp)?)
}

/// Process-local completer used when there is no daemon (Windows default,
/// and Unix fallback). Keeps PATH/spec caches warm across keystrokes.
fn embedded() -> &'static Mutex<Completer> {
    static EMBEDDED: OnceLock<Mutex<Completer>> = OnceLock::new();
    EMBEDDED.get_or_init(|| Mutex::new(Completer::new()))
}

fn complete_embedded(request: &CompleteRequest) -> CompleteResponse {
    let mut c = embedded().lock().unwrap_or_else(|e| e.into_inner());
    c.complete(request)
}

#[cfg(unix)]
mod platform {
    use super::*;
    use std::fs;
    use std::os::unix::net::{UnixListener, UnixStream};
    use std::sync::{Arc, Mutex};

    use crate::paths::socket_path;

    pub fn run_daemon() -> Result<(), IpcError> {
        let dir = crate::paths::state_dir();
        fs::create_dir_all(&dir)?;
        let sock = socket_path();
        if sock.exists() {
            if UnixStream::connect(&sock).is_ok() {
                eprintln!("cli-autocomplete daemon already running on {}", sock.display());
                return Ok(());
            }
            let _ = fs::remove_file(&sock);
        }
        let listener = UnixListener::bind(&sock)?;
        listener.set_nonblocking(false)?;

        let completer = Arc::new(Mutex::new(Completer::new()));
        eprintln!("cli-autocomplete daemon listening on {}", sock.display());

        for stream in listener.incoming() {
            let stream = match stream {
                Ok(s) => s,
                Err(_) => continue,
            };
            let completer = Arc::clone(&completer);
            std::thread::spawn(move || {
                if let Err(e) = serve_client(stream, completer) {
                    eprintln!("client error: {e}");
                }
            });
        }
        Ok(())
    }

    fn serve_client(stream: UnixStream, completer: Arc<Mutex<Completer>>) -> Result<(), IpcError> {
        let mut reader = BufReader::new(stream.try_clone()?);
        let mut writer = stream;
        let mut line = String::new();
        loop {
            line.clear();
            let n = reader.read_line(&mut line)?;
            if n == 0 {
                break;
            }
            let trimmed = line.trim();
            if trimmed.is_empty() {
                continue;
            }
            let mut c = completer.lock().unwrap_or_else(|e| e.into_inner());
            let out = handle_request(&mut c, trimmed)?;
            writeln!(writer, "{out}")?;
            writer.flush()?;
        }
        Ok(())
    }

    pub fn query(request: &CompleteRequest) -> Result<CompleteResponse, IpcError> {
        match query_daemon(request) {
            Ok(resp) => Ok(resp),
            Err(_) => Ok(complete_embedded(request)),
        }
    }

    fn query_daemon(request: &CompleteRequest) -> Result<CompleteResponse, IpcError> {
        let mut stream = UnixStream::connect(socket_path())?;
        stream.set_read_timeout(Some(DAEMON_TIMEOUT))?;
        stream.set_write_timeout(Some(DAEMON_TIMEOUT))?;
        let req = serde_json::to_string(request)?;
        writeln!(stream, "{req}")?;
        let mut reader = BufReader::new(stream);
        let mut line = String::new();
        reader.read_line(&mut line)?;
        Ok(serde_json::from_str(line.trim())?)
    }

    const DAEMON_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(300);
}

#[cfg(windows)]
mod platform {
    use super::*;
    use std::sync::{Arc, Mutex};
    use std::thread;
    use std::time::Duration;

    /// Localhost TCP daemon. Clients that cannot connect fall back to the
    /// process-local completer, so suggestions never depend on the daemon.
    pub fn run_daemon() -> Result<(), IpcError> {
        let listener = std::net::TcpListener::bind("127.0.0.1:0")?;
        let addr = listener.local_addr()?;
        let dir = crate::paths::state_dir();
        std::fs::create_dir_all(&dir)?;
        let port_file = dir.join("daemon.port");
        if let Ok(old) = std::fs::read_to_string(&port_file) {
            if let Ok(port) = old.trim().parse::<u16>() {
                if std::net::TcpStream::connect(format!("127.0.0.1:{port}")).is_ok() {
                    eprintln!("cli-autocomplete daemon already running on 127.0.0.1:{port}");
                    return Ok(());
                }
            }
        }
        std::fs::write(&port_file, addr.port().to_string())?;

        let completer = Arc::new(Mutex::new(Completer::new()));
        eprintln!(
            "cli-autocomplete daemon listening on 127.0.0.1:{} ({})",
            addr.port(),
            port_file.display()
        );

        for stream in listener.incoming() {
            let stream = match stream {
                Ok(s) => s,
                Err(_) => continue,
            };
            let completer = Arc::clone(&completer);
            thread::spawn(move || {
                if let Err(e) = serve_client(stream, completer) {
                    eprintln!("client error: {e}");
                }
            });
        }
        Ok(())
    }

    fn serve_client(
        stream: std::net::TcpStream,
        completer: Arc<Mutex<Completer>>,
    ) -> Result<(), IpcError> {
        stream.set_read_timeout(Some(Duration::from_secs(5)))?;
        stream.set_write_timeout(Some(Duration::from_secs(5)))?;
        let mut reader = BufReader::new(stream.try_clone()?);
        let mut writer = stream;
        let mut line = String::new();
        loop {
            line.clear();
            let n = reader.read_line(&mut line)?;
            if n == 0 {
                break;
            }
            let trimmed = line.trim();
            if trimmed.is_empty() {
                continue;
            }
            let mut c = completer.lock().unwrap_or_else(|e| e.into_inner());
            let out = handle_request(&mut c, trimmed)?;
            writeln!(writer, "{out}")?;
            writer.flush()?;
        }
        Ok(())
    }

    pub fn query(request: &CompleteRequest) -> Result<CompleteResponse, IpcError> {
        match query_daemon(request) {
            Ok(resp) => Ok(resp),
            Err(_) => Ok(complete_embedded(request)),
        }
    }

    fn query_daemon(request: &CompleteRequest) -> Result<CompleteResponse, IpcError> {
        let port_file = crate::paths::state_dir().join("daemon.port");
        let port: u16 = std::fs::read_to_string(&port_file)?.trim().parse().map_err(|_| {
            std::io::Error::new(std::io::ErrorKind::NotFound, "bad daemon.port")
        })?;
        let mut stream = std::net::TcpStream::connect(format!("127.0.0.1:{port}"))?;
        stream.set_read_timeout(Some(Duration::from_millis(300)))?;
        stream.set_write_timeout(Some(Duration::from_millis(300)))?;
        let req = serde_json::to_string(request)?;
        writeln!(stream, "{req}")?;
        let mut reader = BufReader::new(stream);
        let mut line = String::new();
        reader.read_line(&mut line)?;
        Ok(serde_json::from_str(line.trim())?)
    }
}

pub use platform::{query, run_daemon};

pub fn query_or_embedded(request: &CompleteRequest) -> Result<CompleteResponse, IpcError> {
    query(request)
}
