//! The window: one card per thing, an Apply button, and a log.

use crate::plan::{Settings, CONFIRM_PHRASE};
use crate::runner::{self, Msg};
use crate::status::{self, Report, State};
use eframe::egui::{self, Color32, RichText, TextEdit, Ui};
use std::sync::mpsc::{channel, Receiver};
use std::sync::{Arc, Mutex};

pub struct App {
    s: Settings,
    user: String,
    locked: bool,
    report: Arc<Mutex<Option<Report>>>,
    rx: Option<Receiver<Msg>>,
    log: Vec<String>,
    current: Option<String>,
    finished: Option<bool>,
    lockdown_ran: bool,
    picked_gif: Arc<Mutex<Option<String>>>,
    block_input: String,
    block_output: String,
    password: String,
}

impl App {
    pub fn new(ctx: &egui::Context) -> Self {
        let user = status::current_user();
        let app = Self {
            s: Settings::default(),
            locked: status::sudo_dropped(&user),
            user,
            report: Arc::default(),
            rx: None,
            log: vec![],
            current: None,
            finished: None,
            lockdown_ran: false,
            picked_gif: Arc::default(),
            block_input: String::new(),
            block_output: String::new(),
            password: String::new(),
        };
        app.refresh_status(ctx);
        app
    }

    fn refresh_status(&self, ctx: &egui::Context) {
        let (pk, rm, user) = (self.s.packages.clone(), self.s.remove_packages.clone(), self.user.clone());
        let slot = self.report.clone();
        let ctx = ctx.clone();
        std::thread::spawn(move || {
            let r = status::check(&pk, &rm, &user);
            *slot.lock().unwrap() = Some(r);
            ctx.request_repaint();
        });
    }

    fn running(&self) -> bool {
        self.rx.is_some()
    }

    fn apply(&mut self, ctx: &egui::Context) {
        self.log.clear();
        self.finished = None;
        self.lockdown_ran = self.s.lockdown;

        let mut frames = None;
        if self.s.boot && !self.s.boot_gif.trim().is_empty() {
            match crate::anim::gif_to_frames(self.s.boot_gif.trim()) {
                Ok(f) => {
                    self.log.push(format!("boot animation: {} frames at {} fps", f.count, f.fps));
                    frames = Some((f.dir.to_string_lossy().into_owned(), f.fps));
                }
                Err(e) => {
                    self.log.push(format!("boot animation: {e}"));
                    self.finished = Some(false);
                    return;
                }
            }
        }
        let batches = self.s.batches(&self.user, frames.as_ref().map(|(d, f)| (d.as_str(), *f)));
        let (tx, rx) = channel();
        self.rx = Some(rx);
        let ctx = ctx.clone();
        runner::run_all(batches, self.password.clone(), tx, move || ctx.request_repaint());
    }

    fn drain(&mut self, ctx: &egui::Context) {
        let Some(rx) = &self.rx else { return };
        let mut done = false;
        for m in rx.try_iter() {
            match m {
                Msg::Line(l) => self.log.push(l),
                Msg::StepStarted(n) => {
                    self.log.push(format!("▶ {n}"));
                    self.current = Some(n);
                }
                Msg::StepOk(n) => self.log.push(format!("✔ {n}")),
                Msg::StepFailed(n) => self.log.push(format!("✘ {n} failed, stopped here")),
                Msg::Finished(ok) => {
                    self.finished = Some(ok);
                    done = true;
                }
            }
        }
        if done {
            self.rx = None;
            self.current = None;
            self.refresh_status(ctx);
        }
    }

    fn status_badge(&self, ui: &mut Ui, key: &str) {
        let report = self.report.lock().unwrap();
        let Some((state, detail)) = report.as_ref().and_then(|r| r.get(key)).cloned() else {
            ui.label(RichText::new("…").weak());
            return;
        };
        let (text, color) = match state {
            State::Done => ("✔ applied", Color32::from_rgb(90, 180, 110)),
            State::Partial => ("◐ partly", Color32::from_rgb(220, 170, 60)),
            State::No => ("○ not applied", Color32::GRAY),
        };
        if !detail.is_empty() {
            ui.label(RichText::new(detail).weak());
        }
        ui.label(RichText::new(text).color(color));
    }
}

/// A card: optional on/off checkbox, title, status, description, and a body
/// shown only while the card is on.
fn card(
    ui: &mut Ui,
    app: &App,
    on: Option<&mut bool>,
    title: &str,
    status_key: &str,
    desc: &str,
    body: impl FnOnce(&mut Ui),
) {
    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        let mut enabled = true;
        ui.horizontal(|ui| {
            match on {
                Some(b) => {
                    ui.checkbox(b, RichText::new(title).strong());
                    enabled = *b;
                }
                None => {
                    ui.label(RichText::new(title).strong());
                }
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if !status_key.is_empty() {
                    app.status_badge(ui, status_key);
                }
            });
        });
        ui.label(RichText::new(desc).weak());
        if enabled {
            body(ui);
        }
    });
    ui.add_space(4.0);
}

fn field(ui: &mut Ui, label: &str, value: &mut String, width: f32) {
    ui.horizontal(|ui| {
        ui.label(label);
        ui.add(TextEdit::singleline(value).desired_width(width));
    });
}

fn area(ui: &mut Ui, value: &mut String) {
    ui.add(TextEdit::multiline(value).desired_rows(2).desired_width(f32::INFINITY));
}

impl eframe::App for App {
    fn ui(&mut self, ui: &mut Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        self.drain(&ctx);
        if let Some(p) = self.picked_gif.lock().unwrap().take() {
            self.s.boot_gif = p;
        }
        if self.locked {
            self.locked_ui(ui);
        } else {
            self.setup_ui(ui);
        }
    }
}

impl App {
    fn log_panel(&mut self, ui: &mut Ui) {
        egui::Panel::bottom("log").resizable(true).default_size(220.0).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.heading("Log");
                if let Some(c) = &self.current {
                    ui.spinner();
                    ui.label(format!("running {c}"));
                }
                match self.finished {
                    Some(true) => {
                        ui.label(RichText::new("All done.").color(Color32::from_rgb(90, 180, 110)));
                        if self.lockdown_ran {
                            if ui.button("Reboot now").clicked() {
                                let _ = std::process::Command::new("systemctl").arg("reboot").spawn();
                            }
                        } else {
                            ui.label("Log out and back in for keyboard, Plasma and PATH changes.");
                        }
                    }
                    Some(false) => {
                        ui.label(RichText::new("Stopped on an error (see above).").color(Color32::LIGHT_RED));
                    }
                    None => {}
                }
            });
            egui::ScrollArea::vertical().stick_to_bottom(true).auto_shrink([false, false]).show(ui, |ui| {
                for l in &self.log {
                    ui.monospace(l);
                }
            });
        });
    }

    fn setup_ui(&mut self, ui: &mut Ui) {
        let ctx = &ui.ctx().clone();
        self.log_panel(ui);

        egui::Panel::top("top").show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.heading("spellfree");
                ui.label(RichText::new(format!("setting up for {}", self.user)).weak());
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let ready = self.s.lockdown_ready() && !self.running() && !self.password.is_empty();
                    let label = if self.s.lockdown { "Apply and LOCK DOWN" } else { "Apply" };
                    let mut btn = egui::Button::new(RichText::new(label).strong());
                    if self.s.lockdown {
                        btn = btn.fill(Color32::from_rgb(150, 40, 40));
                    }
                    if ui.add_enabled(ready, btn).clicked() {
                        self.apply(ctx);
                    }
                    if ui.add_enabled(!self.running(), egui::Button::new("Refresh status")).clicked() {
                        self.refresh_status(ctx);
                    }
                    ui.add(TextEdit::singleline(&mut self.password).password(true).desired_width(140.0).hint_text("your password"));
                    ui.label("Password:");
                });
            });
        });

        egui::CentralPanel::default().show(ui, |ui| {
            egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| {
                ui.add_enabled_ui(!self.running(), |ui| self.cards(ui, ctx));
            });
        });
    }

    fn cards(&mut self, ui: &mut Ui, ctx: &egui::Context) {
        // Cards borrow `self` immutably for status badges, so settings are
        // moved out for the duration and put back at the end.
        let mut s = std::mem::take(&mut self.s);
        let app: &App = self;

        ui.heading("Software");
        card(ui, app, None, "Apps", "packages", "Installed with apt. Space-separated package names.", |ui| {
            area(ui, &mut s.packages)
        });
        card(ui, app, Some(&mut s.librewolf), "LibreWolf", "librewolf", "Main browser, with usability-first settings. Firefox is removed once it's in.", |ui| {
            ui.checkbox(&mut s.searxng, "Local SearXNG as the search engine (strict safe search, updates weekly)");
        });
        card(ui, app, Some(&mut s.chrome), "Google Chrome", "chrome", "For Claude in Chrome.", |_| {});
        card(ui, app, Some(&mut s.dev_tools), "Dev tools (mise)", "dev", "Installed in your home folder with mise, so they keep updating after lockdown (`mise upgrade`).", |ui| {
            field(ui, "mise tools", &mut s.mise_tools, 300.0);
            ui.checkbox(&mut s.lazyvim, "LazyVim with Rust, TOML, debugging and test extras");
            ui.label("Build packages (apt):");
            area(ui, &mut s.dev_packages);
        });
        card(ui, app, Some(&mut s.ghostty), "Ghostty", "ghostty", "Terminal (AppImage in ~/.local/bin), set as KDE's default. Konsole is removed once it's in.", |_| {});
        card(ui, app, Some(&mut s.keyboards), "Keyboards", "keyboards", "English (US) → Serbian Latin → Japanese (Mozc), cycled with Alt+Shift.", |_| {});
        card(ui, app, Some(&mut s.plasma), "Plasma tweaks", "plasma", "Never sleep, dim or auto-lock; empty taskbar and favorites; Night Light always on.", |_| {});
        card(ui, app, Some(&mut s.mpv), "mpv for everything", "mpv", "Default for images, GIFs, video and music, always looping.", |_| {});
        card(ui, app, Some(&mut s.kwallet_off), "Disable KWallet", "kwallet", "It can't be uninstalled (Plasma needs it), so it's switched off for good.", |_| {});
        card(ui, app, Some(&mut s.usb_writer), "USB writer without admin", "usb", "Lets you write an install USB (ISO Image Writer) after sudo is gone. Internal disks stay protected.", |_| {});
        card(ui, app, Some(&mut s.remove), "Remove apps", "remove", "Purged with apt; Plasma's own pieces are protected. Globs allowed. flatpak/snap/Discover are also blocked from ever coming back.", |ui| {
            area(ui, &mut s.remove_packages)
        });
        let picked = app.picked_gif.clone();
        card(ui, app, Some(&mut s.boot), "Boot screen", "boot", "Quiet boot, hidden GRUB menu, and a splash. Pick a GIF to loop it, or leave empty for Debian's spinner.", |ui| {
            ui.horizontal(|ui| {
                ui.label("GIF");
                ui.add(TextEdit::singleline(&mut s.boot_gif).desired_width(360.0).hint_text("(none: spinner)"));
                if ui.button("Browse…").clicked() {
                    let ctx = ctx.clone();
                    std::thread::spawn(move || {
                        let home = std::env::var("HOME").unwrap_or_default();
                        if let Ok(o) = std::process::Command::new("kdialog").args(["--getopenfilename", &home, "image/gif"]).output() {
                            let p = String::from_utf8_lossy(&o.stdout).trim().to_string();
                            if o.status.success() && !p.is_empty() {
                                *picked.lock().unwrap() = Some(p);
                                ctx.request_repaint();
                            }
                        }
                    });
                }
            });
        });

        ui.add_space(8.0);
        ui.heading("Restrictions");
        card(ui, app, Some(&mut s.dns), "DNS block", "dns", "dnsmasq filters every lookup. Hagezi lists refresh daily; your lists are permanent and cover all subdomains. SafeSearch forced; apps can't use other DNS servers.", |ui| {
            ui.horizontal_wrapped(|ui| {
                ui.label("Hagezi:");
                ui.checkbox(&mut s.hagezi_ultimate, "Ultimate");
                ui.checkbox(&mut s.hagezi_nsfw, "NSFW");
                ui.checkbox(&mut s.hagezi_bypass, "DoH/VPN/Proxy bypass");
            });
            ui.horizontal_wrapped(|ui| {
                ui.label("Your lists:");
                ui.checkbox(&mut s.list_videos, "Video sites");
                ui.checkbox(&mut s.list_music, "Music");
                ui.checkbox(&mut s.list_games, "Games");
            });
            ui.label("Extra domains to block:");
            area(ui, &mut s.extra_domains);
            field(ui, "Never block (exact hosts)", &mut s.allow_hosts, 360.0);
        });
        card(ui, app, Some(&mut s.browser_policies), "Browser lockdown", "policies", "LibreWolf + Chrome: only uBlock Origin, KeePassXC-Browser and Claude allowed; proxy and DNS-over-HTTPS locked off; your blocklist enforced in the browser too. Re-applied after every update.", |_| {});
        card(ui, app, Some(&mut s.domain_blocker), "Block-a-domain after lockdown", "blocker", "Keeps one passwordless helper that can only ADD domains, so this app can still block new sites later.", |_| {});
        card(ui, app, Some(&mut s.curfew), "Internet curfew", "curfew", "No internet at all during this window, every day. The clock and timezone get locked.", |ui| {
            ui.horizontal(|ui| {
                field(ui, "from", &mut s.curfew_start, 60.0);
                field(ui, "to", &mut s.curfew_end, 60.0);
                field(ui, "timezone", &mut s.timezone, 140.0);
            });
        });
        card(ui, app, Some(&mut s.nightlock), "Night screen lock", "nightlock", "The screen keeps re-locking during this window.", |ui| {
            ui.horizontal(|ui| {
                field(ui, "from", &mut s.night_start, 60.0);
                field(ui, "to", &mut s.night_end, 60.0);
                field(ui, "re-lock after (s)", &mut s.night_grace, 40.0);
            });
        });

        ui.add_space(8.0);
        ui.heading("Lockdown");
        card(ui, app, Some(&mut s.lockdown), "Lock GRUB and drop sudo — irreversible", "sudo", "Runs last, only if everything above succeeded. GRUB's editor gets a random password nobody knows (checked so normal boot still works), then your account loses sudo and root is locked. The only way back is reinstalling from a USB stick.", |ui| {
            ui.horizontal(|ui| {
                ui.label(format!("Type {CONFIRM_PHRASE} to enable:"));
                ui.add(TextEdit::singleline(&mut s.confirm).desired_width(140.0));
            });
        });

        self.s = s;
    }

    fn locked_ui(&mut self, ui: &mut Ui) {
        egui::CentralPanel::default().show(ui, |ui| {
            ui.heading("This machine is locked down");
            ui.label("sudo is gone, so nothing here can be loosened. You can still block more sites.");
            ui.add_space(12.0);
            let helper = std::path::Path::new("/usr/local/sbin/spellfree-block").exists();
            if !helper {
                ui.label("The block-a-domain helper isn't installed on this system.");
                return;
            }
            ui.horizontal(|ui| {
                ui.label("Domain or URL:");
                let r = ui.add(TextEdit::singleline(&mut self.block_input).desired_width(320.0).hint_text("example.com"));
                let enter = r.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter));
                if (ui.button("Block").clicked() || enter) && !self.block_input.trim().is_empty() {
                    self.block_output = runner::block_domain(self.block_input.trim());
                    self.block_input.clear();
                }
            });
            if !self.block_output.is_empty() {
                ui.monospace(&self.block_output);
            }
            ui.add_space(8.0);
            ui.label(RichText::new("Blocks include every subdomain and also apply inside LibreWolf and Chrome.").weak());
        });
    }
}
