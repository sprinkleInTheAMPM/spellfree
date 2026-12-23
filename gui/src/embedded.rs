//! The bash scripts and blocklists, compiled into the binary.

macro_rules! script {
    ($name:literal) => {
        include_str!(concat!("../../scripts/", $name))
    };
}

pub const PACKAGES: &str = script!("packages.sh");
pub const SEARXNG: &str = script!("searxng.sh");
pub const SYSTEM_TWEAKS: &str = script!("system-tweaks.sh");

pub const DEV_TOOLS: &str = script!("dev-tools.sh");
pub const LIBREWOLF: &str = script!("librewolf.sh");
pub const PLASMA_TWEAKS: &str = script!("plasma-tweaks.sh");
pub const KEYBOARDS: &str = script!("keyboards.sh");
pub const MPV_DEFAULTS: &str = script!("mpv-defaults.sh");

pub const REMOVE_APPS: &str = script!("remove-apps.sh");
pub const DNS_BLOCK: &str = script!("dns-block.sh");
pub const BROWSER_POLICIES: &str = script!("browser-policies.sh");
pub const DOMAIN_BLOCK: &str = script!("domain-block.sh");
pub const INTERNET_CURFEW: &str = script!("internet-curfew.sh");
pub const NIGHTLOCK: &str = script!("nightlock.sh");
pub const BOOT_SCREEN: &str = script!("boot-screen.sh");
pub const GRUB_LOCK: &str = script!("grub-lock.sh");
pub const DROP_SUDO: &str = script!("drop-sudo.sh");

pub const LIST_VIDEOS: &str = include_str!("../../blocklists/videos.txt");
pub const LIST_MUSIC: &str = include_str!("../../blocklists/music.txt");
pub const LIST_GAMES: &str = include_str!("../../blocklists/videogames.txt");
