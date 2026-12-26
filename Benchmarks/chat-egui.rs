use egui::{Color32, Context, FontId, RawInput, Rect, ScrollArea, Sense, pos2, vec2};
use std::hint::black_box;

unsafe extern "C" { fn thread_cpu_ns() -> u64; }

const ROWS: usize = 10_000;
const VISIBLE: usize = 11;
const WARM: usize = 48;
const SAMPLES: usize = 300;

fn main() {
    let rows: Vec<_> = (0..ROWS)
        .map(|n| (format!("Thread {n}"), format!("Message {n} about the weekend")))
        .collect();
    for step in [1, VISIBLE] {
        let ctx = Context::default();
        let mut elapsed = vec![];
        for i in 0..(WARM + SAMPLES) {
            let start = step*i;
            let mut seen = 0;
            let mut width = 0.;
            let now = unsafe { thread_cpu_ns() };
            let input = RawInput {
                screen_rect: Some(Rect::from_min_size(pos2(0.,0.), vec2(340.,660.))),
                time: Some(i as f64 / 120.),
                ..Default::default()
            };
            let output = ctx.run_ui(input, |ui| {
                seen = 0;
                width = 0.;
                ui.spacing_mut().item_spacing.y = 0.;
                ScrollArea::vertical()
                    .vertical_scroll_offset((start*60) as f32)
                    .show_rows(ui, 60., ROWS, |ui, range| {
                        // show_rows includes one edge row. Time only visible labels.
                        assert_eq!(range.start, start);
                        for r in range.take(VISIBLE) {
                            let (name, preview) = &rows[r];
                            let _ = ui.allocate_exact_size(vec2(310.,60.), Sense::hover());
                            for (s, size) in [(name, 14.), (preview, 13.)] {
                                let line = ui.painter().layout_no_wrap(
                                    s.clone(), FontId::proportional(size), Color32::WHITE
                                );
                                width += line.size().x;
                            }
                            seen += 1;
                        }
                    });
            });
            output.drop_without_applying_deltas();
            black_box(width);
            let ns = unsafe { thread_cpu_ns() } - now;
            assert!(width > 0. && seen == VISIBLE);
            if i >= WARM { elapsed.push(ns); }
        }
        for ns in elapsed { println!("egui {step} {ns}"); }
    }
}
