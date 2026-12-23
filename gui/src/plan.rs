//! What the user ticked, and how that becomes the three shell batches.

use crate::embedded as e;

pub struct Settings {
    // Software
    pub packages: String,
    pub librewolf: bool,
    pub searxng: bool,
    pub chrome: bool,
    pub dev_tools: bool,
    pub dev_packages: String,
    pub mise_tools: String,
    pub lazyvim: bool,
    pub ghostty: bool,
    pub keyboards: bool,
    pub plasma: bool,
    pub mpv: bool,
    pub kwallet_off: bool,
    pub usb_writer: bool,
    pub remove: bool,
    pub remove_packages: String,
    pub boot: bool,
    pub boot_gif: String,
    // Restrictions
    pub dns: bool,
    pub hagezi_ultimate: bool,
    pub hagezi_nsfw: bool,
    pub hagezi_bypass: bool,
    pub list_videos: bool,
    pub list_music: bool,
    pub list_games: bool,
    pub extra_domains: String,
    pub allow_hosts: String,
    pub browser_policies: bool,
    pub domain_blocker: bool,
    pub curfew: bool,
    pub curfew_start: String,
    pub curfew_end: String,
    pub timezone: String,
    pub nightlock: bool,
    pub night_start: String,
    pub night_end: String,
    pub night_grace: String,
    // Lockdown
    pub lockdown: bool,
    pub confirm: String,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            packages: "mpv keepassxc-full blender krita obs-studio kdenlive blanket kcalc isoimagewriter".into(),
            librewolf: true,
            searxng: true,
            chrome: true,
            dev_tools: true,
            dev_packages: "git curl build-essential pkg-config ripgrep fd-find fzf unzip xclip \
                           wl-clipboard libssl-dev cmake clang lld mold gdb"
                .into(),
            mise_tools: "rust node@lts neovim godot".into(),
            lazyvim: true,
            ghostty: true,
            keyboards: true,
            plasma: true,
            mpv: true,
            kwallet_off: true,
            usb_writer: true,
            remove: true,
            remove_packages: "firefox-esr konsole kate kwrite dragonplayer libreoffice* gimp gwenview \
                              okular kmail korganizer kaddressbook akregator kdepim* konqueror \
                              konq-plugins juk kdeaccessibility kmag kmousetool kmouth kontrast orca \
                              khelpcenter plasma-welcome kfind sweeper plasma-discover* kwalletmanager \
                              flatpak snapd steam* xiterm+thai"
                .into(),
            boot: true,
            boot_gif: String::new(),
            dns: true,
            hagezi_ultimate: true,
            hagezi_nsfw: true,
            hagezi_bypass: true,
            list_videos: true,
            list_music: true,
            list_games: true,
            extra_domains: String::new(),
            allow_hosts: "itch.io itch.zone sprinkleintheampm.itch.io".into(),
            browser_policies: true,
            domain_blocker: true,
            curfew: false,
            curfew_start: "23:00".into(),
            curfew_end: "07:00".into(),
            timezone: "Europe/Belgrade".into(),
            nightlock: false,
            night_start: "23:00".into(),
            night_end: "07:00".into(),
            night_grace: "20".into(),
            lockdown: false,
            confirm: String::new(),
        }
    }
}

pub const CONFIRM_PHRASE: &str = "LOCK ME OUT";

/// One script invocation inside a batch.
pub struct Step {
    pub name: &'static str,
    pub script: &'static str,
    pub env: Vec<(&'static str, String)>,
    pub args: Vec<String>,
}

fn step(name: &'static str, script: &'static str) -> Step {
    Step { name, script, env: vec![], args: vec![] }
}

impl Step {
    fn env(mut self, k: &'static str, v: impl Into<String>) -> Self {
        self.env.push((k, v.into()));
        self
    }
    fn args(mut self, a: &[&str]) -> Self {
        self.args = a.iter().map(|s| s.to_string()).collect();
        self
    }
}

pub struct Batch {
    pub label: &'static str,
    pub root: bool,
    pub steps: Vec<Step>,
}

fn words(s: &str) -> impl Iterator<Item = &str> {
    s.split_whitespace()
}

/// Domains from a blocklist file: one per line, `#` comments allowed.
fn list_domains(list: &str) -> impl Iterator<Item = &str> {
    list.lines().map(|l| l.split('#').next().unwrap_or("").trim()).filter(|l| !l.is_empty())
}

impl Settings {
    pub fn lockdown_ready(&self) -> bool {
        !self.lockdown || self.confirm.trim() == CONFIRM_PHRASE
    }

    /// Package names every ticked card needs, on top of the user's list.
    fn install_list(&self) -> String {
        let mut p: Vec<&str> = words(&self.packages).collect();
        if self.dev_tools {
            p.extend(words(&self.dev_packages));
        }
        if self.ghostty {
            p.push("fuse3");
        }
        if self.keyboards {
            p.extend([
                "fcitx5", "fcitx5-mozc", "fcitx5-config-qt", "kde-config-fcitx5", "fcitx5-frontend-gtk3",
                "fcitx5-frontend-gtk4", "fcitx5-frontend-qt6", "mozc-utils-gui", "fonts-noto-cjk",
                "libglib2.0-bin",
            ]);
        }
        if self.plasma {
            p.push("sqlite3");
        }
        if self.mpv {
            p.extend(["mpv", "xdg-utils"]);
        }
        if self.dns || self.curfew {
            p.extend(["nftables", "systemd-timesyncd"]);
        }
        if self.dns {
            p.push("dnsmasq");
        }
        if self.boot {
            p.extend(["plymouth", "plymouth-themes"]);
        }
        let mut seen = std::collections::HashSet::new();
        p.retain(|x| seen.insert(*x));
        p.join(" ")
    }

    fn block_domains(&self) -> String {
        let mut d: Vec<&str> = vec![];
        if self.list_videos {
            d.extend(list_domains(e::LIST_VIDEOS));
        }
        if self.list_music {
            d.extend(list_domains(e::LIST_MUSIC));
        }
        if self.list_games {
            d.extend(list_domains(e::LIST_GAMES));
        }
        d.extend(words(&self.extra_domains));
        d.join(" ")
    }

    fn hagezi(&self) -> String {
        let mut l = vec![];
        if self.hagezi_ultimate {
            l.push("ultimate");
        }
        if self.hagezi_nsfw {
            l.push("nsfw");
        }
        if self.hagezi_bypass {
            l.push("doh-vpn-proxy-bypass");
        }
        l.join(" ")
    }

    /// The three batches: root installs, user config, root removal + restrictions.
    /// `frames` is the directory of boot-animation PNGs, if a GIF was picked.
    pub fn batches(&self, user: &str, frames: Option<(&str, u32)>) -> Vec<Batch> {
        let flag = |b: bool| if b { "1" } else { "0" };

        let mut install = vec![
            step("packages", e::PACKAGES)
                .env("PKG_INSTALL", self.install_list())
                .env("WITH_LIBREWOLF", flag(self.librewolf))
                .env("WITH_CHROME", flag(self.chrome)),
        ];
        if self.searxng {
            install.push(step("searxng", e::SEARXNG));
        }
        if self.kwallet_off || self.usb_writer {
            install.push(
                step("system-tweaks", e::SYSTEM_TWEAKS)
                    .env("KWALLET_OFF", flag(self.kwallet_off))
                    .env("USB_WRITER", flag(self.usb_writer)),
            );
        }

        let mut configure = vec![];
        if self.dev_tools || self.ghostty {
            configure.push(
                step("dev-tools", e::DEV_TOOLS)
                    .env("MISE_TOOLS", if self.dev_tools { self.mise_tools.trim() } else { "" })
                    .env("WITH_LAZYVIM", flag(self.dev_tools && self.lazyvim))
                    .env("WITH_GHOSTTY", flag(self.ghostty)),
            );
        }
        if self.librewolf {
            configure.push(step("librewolf", e::LIBREWOLF));
        }
        if self.plasma {
            configure.push(step("plasma-tweaks", e::PLASMA_TWEAKS));
        }
        if self.keyboards {
            configure.push(step("keyboards", e::KEYBOARDS));
        }
        if self.mpv {
            configure.push(step("mpv-defaults", e::MPV_DEFAULTS));
        }

        let mut restrict = vec![];
        if self.remove {
            restrict.push(
                step("remove-apps", e::REMOVE_APPS)
                    .env("PKG_REMOVE", self.remove_packages.clone())
                    .env("NEED_BEFORE", "konsole:ghostty firefox-esr:librewolf")
                    .env("TARGET_USER", user),
            );
        }
        if self.boot {
            let mut s = step("boot-screen", e::BOOT_SCREEN);
            match frames {
                Some((dir, fps)) => s = s.env("FRAMES_DIR", dir).env("FPS", fps.to_string()),
                None => s = s.args(&["--theme", "spinner"]),
            }
            restrict.push(s);
        }
        if self.dns {
            restrict.push(
                step("dns-block", e::DNS_BLOCK)
                    .env("HAGEZI_LISTS", self.hagezi())
                    .env("BLOCK_DOMAINS", self.block_domains())
                    .env("ALLOW_HOSTS", self.allow_hosts.clone()),
            );
        }
        if self.browser_policies {
            restrict.push(step("browser-policies", e::BROWSER_POLICIES));
        }
        if self.dns && self.domain_blocker {
            restrict.push(step("domain-block", e::DOMAIN_BLOCK).env("TARGET_USER", user));
        }
        if self.curfew {
            restrict.push(
                step("internet-curfew", e::INTERNET_CURFEW)
                    .env("TZ_NAME", self.timezone.trim())
                    .args(&[self.curfew_start.trim(), self.curfew_end.trim()]),
            );
        }
        if self.nightlock {
            restrict.push(step("nightlock", e::NIGHTLOCK).args(&[
                self.night_start.trim(),
                self.night_end.trim(),
                self.night_grace.trim(),
            ]));
        }
        if self.lockdown {
            restrict.push(step("grub-lock", e::GRUB_LOCK));
            restrict.push(
                step("drop-sudo", e::DROP_SUDO)
                    .env("TARGET_USER", user)
                    .env("CONFIRM", self.confirm.trim()),
            );
        }

        [
            Batch { label: "Install (root)", root: true, steps: install },
            Batch { label: "Configure (you)", root: false, steps: configure },
            Batch { label: "Remove & restrict (root)", root: true, steps: restrict },
        ]
        .into_iter()
        .filter(|b| !b.steps.is_empty())
        .collect()
    }
}

/// Single-quote for bash.
fn q(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}

/// Render a batch as one bash script. Each step's script is held in a
/// variable (never fed on stdin, so nothing it runs can swallow the rest),
/// and the first failing step stops the whole batch.
pub fn render(batch: &Batch) -> String {
    let token = format!(
        "SPELLFREE_EOF_{:x}{:x}",
        std::process::id(),
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0)
    );
    let mut out = String::from("#!/bin/bash\nexec 2>&1\n");
    if batch.root {
        out += "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n";
        out += "export DEBIAN_FRONTEND=noninteractive\n";
    }
    for s in &batch.steps {
        assert!(!s.script.contains(&token));
        out += &format!("echo '::step {}'\n", s.name);
        out += &format!("S=$(cat <<'{token}'\n{}\n{token}\n)\n", s.script);
        out += "env";
        for (k, v) in &s.env {
            out += &format!(" {k}={}", q(v));
        }
        out += &format!(" bash -c \"$S\" {}", s.name);
        for a in &s.args {
            out += &format!(" {}", q(a));
        }
        out += " </dev/null\n";
        out += &format!(
            "rc=$?\nif [ $rc -ne 0 ]; then echo \"::fail {0} $rc\"; exit $rc; fi\necho '::ok {0}'\n",
            s.name
        );
    }
    out
}
