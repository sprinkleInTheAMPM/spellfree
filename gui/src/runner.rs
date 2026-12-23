//! Runs the batches one after another in a background thread and streams
//! their output back to the UI.

use crate::plan::{render, Batch};
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc::{RecvTimeoutError, Sender};
use std::time::Duration;
use std::thread;

pub enum Msg {
    Line(String),
    StepStarted(String),
    StepOk(String),
    StepFailed(String),
    /// All batches finished; `true` if everything succeeded.
    Finished(bool),
}

pub fn run_all(batches: Vec<Batch>, password: String, tx: Sender<Msg>, repaint: impl Fn() + Send + 'static) {
    thread::spawn(move || {
        let send = |m: Msg| {
            let _ = tx.send(m);
            repaint();
        };
        for b in &batches {
            send(Msg::Line(format!("──── {} ────", b.label)));
            if !run_batch(b, &password, &send) {
                send(Msg::Finished(false));
                return;
            }
        }
        send(Msg::Finished(true));
    });
}

/// Environment variable the --askpass mode reads the password from.
pub const ASKPASS_VAR: &str = "SPELLFREE_ASKPASS";

fn run_batch(batch: &Batch, password: &str, send: &dyn Fn(Msg)) -> bool {
    let script = render(batch);
    let mut cmd = if batch.root {
        // sudo asks this same binary (in --askpass mode) for the password, so
        // the batch can still be fed on stdin. env_reset keeps the password
        // variable away from the batch itself.
        let mut c = Command::new("sudo");
        c.args(["-A", "-p", "", "/bin/bash", "-s"]);
        c.env("SUDO_ASKPASS", std::env::current_exe().unwrap_or_default());
        c.env(ASKPASS_VAR, password);
        c
    } else {
        let mut c = Command::new("/bin/bash");
        c.arg("-s");
        c
    };
    let mut child = match cmd.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn() {
        Ok(c) => c,
        Err(err) => {
            send(Msg::Line(format!("could not start: {err}")));
            return false;
        }
    };

    let mut stdin = child.stdin.take().expect("piped");
    let writer = thread::spawn(move || {
        let _ = stdin.write_all(script.as_bytes());
    });

    // sudo's own errors arrive on stderr; the batch merges its stderr into stdout.
    let stderr = child.stderr.take().expect("piped");
    let (etx, erx) = std::sync::mpsc::channel();
    thread::spawn(move || {
        for line in BufReader::new(stderr).lines().map_while(Result::ok) {
            let _ = etx.send(line);
        }
    });

    // Read stdout on its own thread and stop when the batch process exits,
    // not at end-of-file: a background process started by a step (e.g. an
    // AppImage mount helper) can inherit the pipe and keep it open forever.
    let stdout = child.stdout.take().expect("piped");
    let (otx, orx) = std::sync::mpsc::channel();
    thread::spawn(move || {
        for line in BufReader::new(stdout).lines().map_while(Result::ok) {
            if otx.send(line).is_err() {
                break;
            }
        }
    });

    let mut failed_step = false;
    let mut started = false;
    let mut handle = |line: String| {
        if let Some(name) = line.strip_prefix("::step ") {
            started = true;
            send(Msg::StepStarted(name.to_string()));
        } else if let Some(name) = line.strip_prefix("::ok ") {
            send(Msg::StepOk(name.to_string()));
        } else if let Some(rest) = line.strip_prefix("::fail ") {
            failed_step = true;
            send(Msg::StepFailed(rest.split(' ').next().unwrap_or(rest).to_string()));
        } else {
            send(Msg::Line(strip_ansi(&line)));
        }
    };
    let status = loop {
        match orx.recv_timeout(Duration::from_millis(200)) {
            Ok(line) => handle(line),
            Err(RecvTimeoutError::Disconnected) => break child.wait(),
            Err(RecvTimeoutError::Timeout) => {
                if let Ok(Some(st)) = child.try_wait() {
                    // Exited: collect what is still buffered, then move on.
                    while let Ok(line) = orx.recv_timeout(Duration::from_millis(300)) {
                        handle(line);
                    }
                    break Ok(st);
                }
            }
        }
    };
    let _ = writer.join();
    for line in erx.try_iter() {
        send(Msg::Line(line));
    }

    match status {
        Ok(s) if s.success() && !failed_step => true,
        Ok(s) => {
            if batch.root && !started {
                send(Msg::Line("wrong password, or this account has no sudo; nothing in this batch ran".into()));
            } else {
                send(Msg::Line(format!("batch stopped ({s})")));
            }
            false
        }
        Err(err) => {
            send(Msg::Line(format!("wait failed: {err}")));
            false
        }
    }
}

/// Post-lockdown: add a domain through the passwordless helper.
pub fn block_domain(domain: &str) -> String {
    match Command::new("sudo").args(["-n", "/usr/local/sbin/spellfree-block", domain]).output() {
        Ok(o) => {
            let mut s = String::from_utf8_lossy(&o.stdout).into_owned();
            s += &String::from_utf8_lossy(&o.stderr);
            if s.trim().is_empty() {
                s = format!("exit status {}", o.status);
            }
            s
        }
        Err(err) => format!("could not run sudo: {err}"),
    }
}

/// Drop terminal color codes (ESC [ ... letter) so the log stays readable.
fn strip_ansi(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\x1b' && chars.peek() == Some(&'[') {
            chars.next();
            for c in chars.by_ref() {
                if c.is_ascii_alphabetic() {
                    break;
                }
            }
        } else {
            out.push(c);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    #[test]
    fn strips_colors() {
        assert_eq!(super::strip_ansi("\x1b[1;34m==>\x1b[0m hi"), "==> hi");
    }
}
