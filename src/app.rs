use crate::config::{Loaded, Settings, State};
use crate::game::{self, Running};
use crate::saves::{self, Entry, Kind, Live, Store};
use eframe::egui;
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const POLL: Duration = Duration::from_secs(2);
const CLOSE_GRACE: Duration = Duration::from_secs(10);

#[derive(Clone, Copy, PartialEq)]
enum Tab {
    Saves(Kind),
    Recent,
    Autosave,
    Settings,
}

#[derive(Clone)]
enum Action {
    Save { kind: Kind, name: String },
    Load { kind: Kind, entry: Entry },
    Delete(Entry),
    Autosave { on_exit: bool },
    Play { ew: bool },
}

struct Confirm {
    title: String,
    body: String,
    ok: String,
    action: Action,
    focused: bool,
}

enum Msg {
    Log(String),
    Done(Result<String, String>),
}

/// Text fields for settings; empty means auto-detect.
#[derive(Default)]
struct SettingsForm {
    data_dir: String,
    save_root: String,
    ew_state: String,
    proxy_exe: String,
    autosave_secs: u64,
    recent_limit: usize,
}

fn path_str(p: &Option<PathBuf>) -> String {
    p.as_ref().map(|p| p.display().to_string()).unwrap_or_default()
}

fn opt_path(s: &str) -> Option<PathBuf> {
    let s = s.trim();
    (!s.is_empty()).then(|| PathBuf::from(s))
}

impl SettingsForm {
    fn from(s: &Settings) -> Self {
        Self {
            data_dir: path_str(&s.data_dir),
            save_root: path_str(&s.noita_save_root),
            ew_state: path_str(&s.ew_save_state),
            proxy_exe: path_str(&s.proxy_exe),
            autosave_secs: s.autosave_secs,
            recent_limit: s.recent_limit,
        }
    }
    fn apply(&self, s: &mut Settings) {
        s.data_dir = opt_path(&self.data_dir);
        s.noita_save_root = opt_path(&self.save_root);
        s.ew_save_state = opt_path(&self.ew_state);
        s.proxy_exe = opt_path(&self.proxy_exe);
        s.autosave_secs = self.autosave_secs;
        s.recent_limit = self.recent_limit.max(1);
    }
}

#[derive(Default)]
struct Lists {
    named: Vec<(Kind, Vec<Entry>)>,
    recent: Vec<(Kind, Vec<Entry>)>,
    autosave: Option<Entry>,
}

impl Lists {
    fn load(store: &Store) -> Self {
        Self {
            named: Kind::ALL.iter().map(|&k| (k, store.list(k))).collect(),
            recent: Kind::ALL.iter().map(|&k| (k, store.recent(k))).collect(),
            autosave: store.autosave(),
        }
    }
    fn named(&self, k: Kind) -> &[Entry] {
        self.named.iter().find(|(x, _)| *x == k).map(|(_, v)| v.as_slice()).unwrap_or(&[])
    }
    fn recent(&self, k: Kind) -> &[Entry] {
        self.recent.iter().find(|(x, _)| *x == k).map(|(_, v)| v.as_slice()).unwrap_or(&[])
    }
}

pub struct App {
    settings: Settings,
    form: SettingsForm,
    state: Arc<Mutex<State>>,
    tab: Tab,
    recent_kind: Kind,
    selected: Option<PathBuf>,
    name: String,
    running: Running,
    last_poll: Instant,
    last_autosave: Instant,
    pending_exit_autosave: bool,
    worker: Option<(String, Receiver<Msg>)>,
    log: Vec<String>,
    confirm: Option<Confirm>,
    lists: Lists,
}

impl App {
    pub fn new() -> Self {
        let settings = Settings::load();
        let state = State::load(&settings.data_dir());
        let mut app = Self {
            form: SettingsForm::from(&settings),
            settings,
            state: Arc::new(Mutex::new(state)),
            tab: Tab::Saves(Kind::Run),
            recent_kind: Kind::Run,
            selected: None,
            name: String::new(),
            running: Running::default(),
            last_poll: Instant::now() - POLL,
            last_autosave: Instant::now(),
            pending_exit_autosave: false,
            worker: None,
            log: Vec::new(),
            confirm: None,
            lists: Lists::default(),
        };
        app.refresh_lists();
        match app.live() {
            Some(l) => app.log(format!("Live save: {}", l.save00.display())),
            None => app.log("Noita save folder not found. Set it in Settings.".into()),
        }
        app
    }

    fn store(&self) -> Store {
        Store { root: self.settings.data_dir() }
    }

    fn live(&self) -> Option<Live> {
        Some(Live { save00: self.settings.save_root()?.join("save00"), ew_state: self.settings.ew_state() })
    }

    fn refresh_lists(&mut self) {
        self.lists = Lists::load(&self.store());
    }

    fn log(&mut self, s: String) {
        let t = chrono::Local::now().format("%H:%M:%S");
        self.log.push(format!("{t}  {s}"));
        if self.log.len() > 500 {
            self.log.drain(..100);
        }
    }

    fn busy(&self) -> bool {
        self.worker.is_some()
    }

    fn spawn(
        &mut self,
        ctx: &egui::Context,
        label: &str,
        job: impl FnOnce(&dyn Fn(String)) -> Result<String, String> + Send + 'static,
    ) {
        let (tx, rx): (Sender<Msg>, Receiver<Msg>) = channel();
        let ctx = ctx.clone();
        std::thread::spawn(move || {
            let log = |s: String| {
                let _ = tx.send(Msg::Log(s));
                ctx.request_repaint();
            };
            let res = job(&log);
            let _ = tx.send(Msg::Done(res));
            ctx.request_repaint();
        });
        self.worker = Some((label.to_string(), rx));
    }

    fn poll_worker(&mut self) {
        let Some((_, rx)) = &self.worker else { return };
        let mut msgs = Vec::new();
        let mut done = false;
        while let Ok(m) = rx.try_recv() {
            match m {
                Msg::Log(s) => msgs.push(s),
                Msg::Done(Ok(s)) => {
                    msgs.push(s);
                    done = true;
                }
                Msg::Done(Err(e)) => {
                    msgs.push(format!("Error: {e}"));
                    done = true;
                }
            }
        }
        for m in msgs {
            self.log(m);
        }
        if done {
            self.worker = None;
            self.refresh_lists();
        }
    }

    fn poll_game(&mut self, ctx: &egui::Context) {
        if self.last_poll.elapsed() < POLL {
            return;
        }
        self.last_poll = Instant::now();
        let prev = self.running;
        self.running = game::status(self.settings.proxy_exe.as_deref());
        if prev.noita != self.running.noita {
            self.log(format!("Noita {}", if self.running.noita { "started" } else { "exited" }));
            if self.running.noita {
                self.last_autosave = Instant::now();
            } else if self.settings.autosave_secs > 0 {
                self.pending_exit_autosave = true;
            }
        }
        if self.busy() {
            return;
        }
        if self.pending_exit_autosave {
            self.pending_exit_autosave = false;
            self.run(ctx, Action::Autosave { on_exit: true });
        } else if self.running.noita
            && self.settings.autosave_secs > 0
            && self.last_autosave.elapsed() >= Duration::from_secs(self.settings.autosave_secs)
        {
            self.last_autosave = Instant::now();
            self.run(ctx, Action::Autosave { on_exit: false });
        }
    }

    /// Route an action through a confirmation when it can lose something.
    fn request(&mut self, ctx: &egui::Context, action: Action) {
        let confirm = match &action {
            Action::Load { kind, entry } => {
                let mut body = format!("Load {} \"{}\" into the live save?", kind.label(), entry.name);
                body += "\nThe current state is backed up to Recent first.";
                let r = self.running;
                if r.noita || r.proxy {
                    let what = match (r.noita, r.proxy) {
                        (true, true) => "Noita and the Entangled Worlds proxy",
                        (true, false) => "Noita",
                        _ => "the Entangled Worlds proxy",
                    };
                    body += &format!(
                        "\n\n{what} will be closed and restarted. Progress since the game last wrote its save will be lost."
                    );
                }
                if !self.settings.cloud_warned {
                    body += "\n\nSteam Cloud syncs this save. On the next launch Steam may report a conflict or restore its cloud copy over the loaded save. Turn off Steam Cloud for Noita, or pick the local copy when Steam asks. This warning is shown once.";
                }
                let ok = if r.noita || r.proxy { "Close game and load" } else { "Load" };
                Some((format!("Load {}", kind.label()), body, ok.to_string()))
            }
            Action::Delete(e) => Some((
                "Delete save".to_string(),
                format!("Delete \"{}\"? This cannot be undone.", e.name),
                "Delete".to_string(),
            )),
            _ => None,
        };
        match confirm {
            Some((title, body, ok)) => {
                self.confirm = Some(Confirm { title, body, ok, action, focused: false })
            }
            None => self.run(ctx, action),
        }
    }

    fn run(&mut self, ctx: &egui::Context, action: Action) {
        if self.busy() {
            return;
        }
        let Some(live) = self.live() else {
            self.log("Noita save folder not found. Set it in Settings.".into());
            return;
        };
        let store = self.store();
        let state = self.state.clone();
        let data_dir = self.settings.data_dir();
        let proxy = self.settings.proxy_exe.clone();
        let limit = self.settings.recent_limit;
        let running = self.running;

        match action {
            Action::Save { kind, name } => {
                let check = running.noita || (kind == Kind::Ew && running.proxy);
                self.spawn(ctx, "Saving", move |_| {
                    store
                        .save_named(&live, kind, &name, check)
                        .map(|_| format!("Saved {} \"{}\"", kind.label(), name.trim()))
                        .map_err(|e| e.to_string())
                });
                self.name.clear();
            }
            Action::Load { kind, entry } => {
                if !self.settings.cloud_warned {
                    self.settings.cloud_warned = true;
                    self.save_settings();
                }
                self.spawn(ctx, "Loading", move |log| {
                    let res = (|| -> std::io::Result<String> {
                        let r = game::status(proxy.as_deref());
                        if r.noita {
                            log("Closing Noita...".into());
                            game::close(game::NOITA, CLOSE_GRACE)?;
                        }
                        if r.proxy {
                            log("Closing the Entangled Worlds proxy...".into());
                            game::close_proxy(proxy.as_deref(), CLOSE_GRACE)?;
                        }
                        let loaded = state.lock().unwrap().loaded.get(kind.dir()).cloned();
                        log(store.backup_to_recent(&live, kind, loaded.as_ref(), limit)?);
                        live.restore(kind, &entry.data())?;
                        {
                            let mut st = state.lock().unwrap();
                            let l = Loaded { name: entry.name.clone(), hash: entry.meta.hash.clone() };
                            st.loaded.insert(kind.dir().to_string(), l);
                            st.save(&data_dir)?;
                        }
                        let mut msg = format!("Loaded {} \"{}\"", kind.label(), entry.name);
                        if r.proxy {
                            if let Some(p) = &proxy {
                                game::launch_proxy(p)?;
                                msg += ", restarted the proxy";
                            }
                        } else if r.noita {
                            game::launch_steam()?;
                            msg += ", restarted Noita";
                        }
                        Ok(msg)
                    })();
                    res.map_err(|e| e.to_string())
                });
            }
            Action::Delete(entry) => {
                self.spawn(ctx, "Deleting", move |_| {
                    store.delete(&entry).map(|_| format!("Deleted \"{}\"", entry.name)).map_err(|e| e.to_string())
                });
                self.selected = None;
            }
            Action::Autosave { on_exit } => {
                let kind = if running.proxy { Kind::Ew } else { Kind::Run };
                self.spawn(ctx, "Autosaving", move |_| {
                    let res = (|| -> std::io::Result<String> {
                        if !live.has_run() {
                            return Ok("Autosave skipped: no run in save00".into());
                        }
                        let last = state.lock().unwrap().autosave_hash.clone();
                        if last.is_some_and(|h| live.hash(kind).is_ok_and(|now| now == h)) {
                            return Ok("Autosave skipped: run unchanged".into());
                        }
                        let meta = store.write_autosave(&live, kind, !on_exit)?;
                        let mut st = state.lock().unwrap();
                        st.autosave_hash = Some(meta.hash);
                        st.save(&data_dir)?;
                        Ok(format!("Autosaved {}{}", kind.label(), if on_exit { " on game exit" } else { "" }))
                    })();
                    res.map_err(|e| format!("autosave failed: {e}"))
                });
            }
            Action::Play { ew } => {
                let res = if ew {
                    match &proxy {
                        Some(p) => game::launch_proxy(p),
                        None => Err(std::io::Error::other("proxy path not set")),
                    }
                } else {
                    game::launch_steam()
                };
                match res {
                    Ok(()) => self.log(if ew { "Started the Entangled Worlds proxy" } else { "Started Noita via Steam" }.into()),
                    Err(e) => self.log(format!("Error: launch failed: {e}")),
                }
            }
        }
    }

    fn save_settings(&mut self) {
        if let Err(e) = self.settings.save() {
            self.log(format!("Error: saving settings: {e}"));
        }
    }

    // ---- UI ----

    fn top_bar(&mut self, ui: &mut egui::Ui, act: &mut Option<Action>) {
        ui.horizontal(|ui| {
            ui.heading("Noita Multiverse");
            ui.separator();
            status_dot(ui, "Noita", self.running.noita);
            status_dot(ui, "Proxy", self.running.proxy);
            ui.separator();
            let idle = !self.running.noita && !self.busy();
            if ui.add_enabled(idle, egui::Button::new("Play")).clicked() {
                *act = Some(Action::Play { ew: false });
            }
            let ew_ok = idle && self.settings.proxy_exe.is_some() && !self.running.proxy;
            if ui
                .add_enabled(ew_ok, egui::Button::new("Play with Entangled Worlds"))
                .on_disabled_hover_text("Set the proxy executable in Settings")
                .clicked()
            {
                *act = Some(Action::Play { ew: true });
            }
            if let Some((label, _)) = &self.worker {
                ui.separator();
                ui.spinner();
                ui.label(format!("{label}..."));
            }
        });
        ui.horizontal(|ui| {
            let tabs = [
                (Tab::Saves(Kind::Run), "Runs"),
                (Tab::Saves(Kind::Unlocks), "Unlocks"),
                (Tab::Saves(Kind::Ew), "Entangled Worlds"),
                (Tab::Recent, "Recent"),
                (Tab::Autosave, "Autosave"),
                (Tab::Settings, "Settings"),
            ];
            for (t, label) in tabs {
                if ui.selectable_label(self.tab == t, label).clicked() && self.tab != t {
                    self.tab = t;
                    self.selected = None;
                }
            }
        });
    }

    fn entry_list(ui: &mut egui::Ui, entries: &[Entry], selected: &mut Option<PathBuf>) {
        if entries.is_empty() {
            ui.weak("Nothing here yet.");
            return;
        }
        egui::ScrollArea::vertical().auto_shrink([false, true]).max_height(ui.available_height() - 40.0).show(
            ui,
            |ui| {
                for e in entries {
                    let mut text = format!("{}    {}", e.name, e.meta.created);
                    if !e.meta.note.is_empty() {
                        text += &format!("    ({})", e.meta.note);
                    }
                    let is_sel = selected.as_ref() == Some(&e.path);
                    if ui.selectable_label(is_sel, text).clicked() {
                        *selected = Some(e.path.clone());
                    }
                }
            },
        );
    }

    fn find_selected<'a>(&self, entries: &'a [Entry]) -> Option<&'a Entry> {
        entries.iter().find(|e| Some(&e.path) == self.selected.as_ref())
    }

    fn saves_tab(&mut self, ui: &mut egui::Ui, kind: Kind, act: &mut Option<Action>) {
        let ew_missing = kind == Kind::Ew && self.settings.ew_state().is_none();
        ui.horizontal(|ui| {
            ui.add(egui::TextEdit::singleline(&mut self.name).hint_text("name").desired_width(220.0));
            let ok = !self.busy() && saves::valid_name(&self.name) && self.live().is_some() && !ew_missing;
            if ui.add_enabled(ok, egui::Button::new(format!("Save current {}", kind.label()))).clicked() {
                *act = Some(Action::Save { kind, name: self.name.clone() });
            }
        });
        if ew_missing {
            ui.colored_label(ui.visuals().warn_fg_color, "Entangled Worlds save_state folder not set.");
        }
        ui.separator();
        let entries = self.lists.named(kind).to_vec();
        Self::entry_list(ui, &entries, &mut self.selected);
        self.selection_buttons(ui, kind, &entries, true, act);
    }

    fn selection_buttons(&self, ui: &mut egui::Ui, kind: Kind, entries: &[Entry], deletable: bool, act: &mut Option<Action>) {
        let sel = self.find_selected(entries);
        ui.separator();
        ui.horizontal(|ui| {
            let ok = sel.is_some() && !self.busy() && self.live().is_some();
            if ui.add_enabled(ok, egui::Button::new("Load selected")).clicked() {
                *act = Some(Action::Load { kind, entry: sel.unwrap().clone() });
            }
            if deletable && ui.add_enabled(sel.is_some() && !self.busy(), egui::Button::new("Delete selected")).clicked() {
                *act = Some(Action::Delete(sel.unwrap().clone()));
            }
        });
    }

    fn recent_tab(&mut self, ui: &mut egui::Ui, act: &mut Option<Action>) {
        ui.horizontal(|ui| {
            for k in Kind::ALL {
                if ui.selectable_label(self.recent_kind == k, k.label()).clicked() && self.recent_kind != k {
                    self.recent_kind = k;
                    self.selected = None;
                }
            }
        });
        ui.weak(format!(
            "Saves replaced by a load. The newest {} per kind are kept.",
            self.settings.recent_limit
        ));
        ui.separator();
        let kind = self.recent_kind;
        let entries = self.lists.recent(kind).to_vec();
        Self::entry_list(ui, &entries, &mut self.selected);
        self.selection_buttons(ui, kind, &entries, false, act);
    }

    fn autosave_tab(&mut self, ui: &mut egui::Ui, act: &mut Option<Action>) {
        match self.settings.autosave_secs {
            0 => ui.label("Autosave is off. Set an interval in Settings."),
            s => ui.label(format!("Every {} while Noita runs, and once when it exits.", fmt_secs(s))),
        };
        ui.separator();
        match self.lists.autosave.clone() {
            None => {
                ui.weak("No autosave yet.");
            }
            Some(e) => {
                ui.label(format!("{}    {}", e.meta.kind.label(), e.meta.created));
                let ok = !self.busy() && self.live().is_some();
                if ui.add_enabled(ok, egui::Button::new("Load autosave")).clicked() {
                    *act = Some(Action::Load { kind: e.meta.kind, entry: Entry { name: "autosave".into(), ..e } });
                }
            }
        }
    }

    fn settings_tab(&mut self, ui: &mut egui::Ui) {
        let detected_root = crate::config::detect_save_root();
        let detected_ew = crate::config::default_ew_state();
        let f = &mut self.form;
        egui::Grid::new("settings").num_columns(2).spacing([12.0, 8.0]).show(ui, |ui| {
            path_row(ui, "App data folder", &mut f.data_dir, &Some(crate::config::default_app_dir()));
            path_row(ui, "Noita save folder", &mut f.save_root, &detected_root);
            path_row(ui, "Entangled Worlds save_state", &mut f.ew_state, &detected_ew);
            path_row(ui, "Entangled Worlds proxy executable", &mut f.proxy_exe, &None);
            ui.label("Autosave interval (seconds, 0 = off)");
            ui.add(egui::DragValue::new(&mut f.autosave_secs).range(0..=86400).speed(10));
            ui.end_row();
            ui.label("Recent entries per kind");
            ui.add(egui::DragValue::new(&mut f.recent_limit).range(1..=1000));
            ui.end_row();
        });
        ui.weak("Empty path fields use the detected default, shown greyed out.");
        ui.add_space(8.0);
        if ui.button("Apply").clicked() {
            self.form.apply(&mut self.settings);
            self.save_settings();
            *self.state.lock().unwrap() = State::load(&self.settings.data_dir());
            self.refresh_lists();
            self.log("Settings saved".into());
        }
    }

    fn confirm_modal(&mut self, ctx: &egui::Context, act: &mut Option<Action>) {
        let Some(c) = &mut self.confirm else { return };
        let mut close = false;
        egui::Modal::new(egui::Id::unique("confirm")).show(ctx, |ui| {
            ui.set_max_width(460.0);
            ui.heading(&c.title);
            ui.add_space(6.0);
            ui.label(&c.body);
            ui.add_space(10.0);
            ui.horizontal(|ui| {
                let cancel = ui.button("Cancel");
                if !c.focused {
                    cancel.request_focus();
                    c.focused = true;
                }
                if cancel.clicked() || ui.input(|i| i.key_pressed(egui::Key::Escape)) {
                    close = true;
                }
                if ui.button(&c.ok).clicked() {
                    *act = Some(c.action.clone());
                    close = true;
                }
            });
        });
        if close {
            self.confirm = None;
        }
    }
}

fn status_dot(ui: &mut egui::Ui, label: &str, on: bool) {
    let color = if on { egui::Color32::from_rgb(80, 180, 90) } else { ui.visuals().weak_text_color() };
    ui.colored_label(color, "●");
    ui.label(format!("{label}: {}", if on { "running" } else { "not running" }));
}

fn path_row(ui: &mut egui::Ui, label: &str, value: &mut String, default: &Option<PathBuf>) {
    ui.label(label);
    let hint = default.as_ref().map(|p| p.display().to_string()).unwrap_or_else(|| "not set".into());
    ui.add(egui::TextEdit::singleline(value).hint_text(hint).desired_width(520.0));
    ui.end_row();
}

fn fmt_secs(s: u64) -> String {
    if s % 60 == 0 { format!("{} min", s / 60) } else { format!("{s} s") }
}

impl eframe::App for App {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        self.poll_worker();
        self.poll_game(&ctx);
        ctx.request_repaint_after(Duration::from_secs(1));

        let mut act = None;
        egui::Panel::top("top").show(ui, |ui| {
            ui.add_space(4.0);
            self.top_bar(ui, &mut act);
            ui.add_space(2.0);
        });
        egui::Panel::bottom("log").resizable(true).default_size(140.0).show(ui, |ui| {
            egui::ScrollArea::vertical().stick_to_bottom(true).auto_shrink([false, false]).show(ui, |ui| {
                for l in &self.log {
                    ui.monospace(l);
                }
            });
        });
        egui::CentralPanel::default().show(ui, |ui| match self.tab {
            Tab::Saves(k) => self.saves_tab(ui, k, &mut act),
            Tab::Recent => self.recent_tab(ui, &mut act),
            Tab::Autosave => self.autosave_tab(ui, &mut act),
            Tab::Settings => self.settings_tab(ui),
        });

        let mut confirmed = None;
        self.confirm_modal(&ctx, &mut confirmed);
        if let Some(a) = act {
            self.request(&ctx, a);
        }
        if let Some(a) = confirmed {
            self.run(&ctx, a);
        }
    }
}
