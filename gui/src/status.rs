//! Read-only checks of what is already applied. Everything here runs as the
//! user and only reads world-readable state.

use std::collections::HashMap;
use std::path::Path;
use std::process::Command;

#[derive(Clone, Copy, PartialEq)]
pub enum State {
    Done,
    Partial,
    No,
}

pub type Report = HashMap<&'static str, (State, String)>;

fn home() -> String {
    std::env::var("HOME").unwrap_or_default()
}

fn exists(p: &str) -> bool {
    Path::new(p).exists()
}

fn read(p: &str) -> String {
    std::fs::read_to_string(p).unwrap_or_default()
}

fn out(cmd: &str, args: &[&str]) -> Option<String> {
    let o = Command::new(cmd).args(args).output().ok()?;
    o.status.success().then(|| String::from_utf8_lossy(&o.stdout).into_owned())
}

fn yes(ok: bool, detail: &str) -> (State, String) {
    (if ok { State::Done } else { State::No }, detail.to_string())
}

fn ratio(have: usize, want: usize) -> (State, String) {
    let s = match have {
        0 if want > 0 => State::No,
        h if h >= want => State::Done,
        _ => State::Partial,
    };
    (s, format!("{have}/{want}"))
}

/// Installed packages among the given names (globs are skipped).
fn installed_count(names: &str) -> (usize, usize) {
    let names: Vec<&str> = names.split_whitespace().filter(|n| !n.contains('*')).collect();
    if names.is_empty() {
        return (0, 0); // dpkg-query with no names would list every package
    }
    let mut args = vec!["-W", "-f=${db:Status-Status}\n"];
    args.extend(names.iter().copied());
    let o = Command::new("dpkg-query").args(&args).output();
    let have = o.map(|o| String::from_utf8_lossy(&o.stdout).lines().filter(|l| *l == "installed").count()).unwrap_or(0);
    (have, names.len())
}

pub fn current_user() -> String {
    std::env::var("USER").ok().filter(|u| !u.is_empty()).or_else(|| out("id", &["-un"]).map(|s| s.trim().into())).unwrap_or_default()
}

/// True once the user is no longer in the sudo group (per /etc/group, not
/// this session's possibly stale group list).
pub fn sudo_dropped(user: &str) -> bool {
    let line = read("/etc/group").lines().find(|l| l.starts_with("sudo:")).unwrap_or("").to_string();
    !line.rsplit(':').next().unwrap_or("").split(',').any(|m| m == user)
}

pub fn check(packages: &str, remove: &str, user: &str) -> Report {
    let h = home();
    let mut r = Report::new();

    let (have, want) = installed_count(packages);
    r.insert("packages", ratio(have, want));
    r.insert("librewolf", yes(exists("/usr/bin/librewolf"), ""));
    r.insert(
        "searxng",
        yes(exists("/etc/systemd/system/searxng.service"), if exists("/etc/systemd/system/spellfree-searxng-update.timer") { "auto-updates" } else { "" }),
    );
    r.insert("chrome", yes(exists("/opt/google/chrome/chrome"), ""));
    r.insert("dev", yes(exists(&format!("{h}/.local/bin/mise")), ""));
    r.insert("ghostty", yes(exists(&format!("{h}/.local/bin/ghostty")), ""));
    r.insert("keyboards", yes(read(&format!("{h}/.config/fcitx5/profile")).contains("mozc"), ""));
    r.insert(
        "plasma",
        yes(out("kreadconfig6", &["--file", "kscreenlockerrc", "--group", "Daemon", "--key", "Autolock"]).is_some_and(|s| s.trim() == "false"), ""),
    );
    r.insert("mpv", yes(read(&format!("{h}/.config/mpv/mpv.conf")).contains("loop-file=inf"), ""));
    r.insert("kwallet", yes(read("/etc/xdg/kwalletrc").contains("Enabled=false"), ""));
    r.insert("usb", yes(exists("/etc/polkit-1/rules.d/50-spellfree-usb-writer.rules"), ""));

    let (left, total) = installed_count(remove);
    r.insert(
        "remove",
        (if left == 0 { State::Done } else { State::Partial }, format!("{left} of {total} still installed")),
    );

    let plymouth = read("/etc/plymouth/plymouthd.conf");
    let theme = plymouth.lines().find_map(|l| l.strip_prefix("Theme=")).unwrap_or("").to_string();
    r.insert("boot", yes(read("/etc/default/grub").contains("splash") && !theme.is_empty(), &theme));

    let resolv_ok = read("/etc/resolv.conf").contains("nameserver 127.0.0.1");
    let immutable = out("lsattr", &["/etc/resolv.conf"]).is_some_and(|s| s.split_whitespace().next().unwrap_or("").contains('i'));
    let hagezi = read("/var/lib/spellfree/hagezi.conf").lines().count();
    let dns = match (exists("/etc/dnsmasq.d/spellfree.conf"), resolv_ok && immutable) {
        (true, true) => (State::Done, format!("{hagezi} Hagezi domains")),
        (false, false) => (State::No, String::new()),
        _ => (State::Partial, "resolv.conf not locked".into()),
    };
    r.insert("dns", dns);

    r.insert(
        "policies",
        yes(exists("/usr/local/sbin/spellfree-browser-policies") && exists("/etc/apt/apt.conf.d/99spellfree-browser-policies"), ""),
    );
    r.insert("blocker", yes(exists("/usr/local/sbin/spellfree-block"), ""));

    let curfew = read("/etc/nftables.d/10-spellfree-curfew.nft");
    let window = curfew.lines().find_map(|l| l.strip_prefix("# All egress blocked ")).unwrap_or("").to_string();
    r.insert("curfew", yes(!curfew.is_empty(), &window));

    let night = read("/etc/systemd/system/nightlock.service");
    let desc = night.lines().find_map(|l| l.strip_prefix("Description=")).unwrap_or("").to_string();
    r.insert("nightlock", yes(!night.is_empty(), &desc));

    // grub.cfg becomes root-only once it holds a password; the snippet that
    // adds it stays readable.
    r.insert("grub", yes(exists("/etc/grub.d/01_superusers"), ""));
    r.insert("sudo", yes(sudo_dropped(user), ""));
    r
}
