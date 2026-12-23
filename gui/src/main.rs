mod anim;
mod app;
mod embedded;
mod plan;
mod runner;
mod status;

fn main() -> eframe::Result {
    let args: Vec<String> = std::env::args().collect();

    // sudo calls us back as its askpass helper (see runner.rs). The variable
    // is only ever set in the environment we give sudo.
    if let Ok(password) = std::env::var(runner::ASKPASS_VAR) {
        println!("{password}");
        return Ok(());
    }

    // `spellfree --print-batches DIR`: write the batches the Apply button
    // would run with the default settings, without running anything.
    if args.get(1).map(String::as_str) == Some("--print-batches") {
        let dir = std::path::PathBuf::from(args.get(2).map(String::as_str).unwrap_or("."));
        std::fs::create_dir_all(&dir).expect("create output dir");
        let mut s = plan::Settings::default();
        if args.iter().any(|a| a == "--all") {
            s.curfew = true;
            s.nightlock = true;
        }
        for (i, b) in s.batches(&status::current_user(), None).iter().enumerate() {
            let name = format!("{}-{}.sh", i + 1, if b.root { "root" } else { "user" });
            std::fs::write(dir.join(&name), plan::render(b)).expect("write batch");
            println!("{name}: {} ({} steps)", b.label, b.steps.len());
        }
        return Ok(());
    }

    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_title("spellfree")
            .with_app_id("spellfree")
            .with_inner_size([820.0, 900.0]),
        ..Default::default()
    };
    eframe::run_native("spellfree", options, Box::new(|cc| Ok(Box::new(app::App::new(&cc.egui_ctx)))))
}
