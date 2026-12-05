#![cfg_attr(windows, windows_subsystem = "windows")]

mod app;
mod config;
mod fsutil;
mod game;
mod saves;

fn main() -> eframe::Result {
    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_title("Noita Multiverse")
            .with_inner_size([900.0, 600.0]),
        ..Default::default()
    };
    eframe::run_native("Noita Multiverse", options, Box::new(|_cc| Ok(Box::new(app::App::new()))))
}
