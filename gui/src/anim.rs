//! Turn a GIF into the numbered PNG frames boot-screen.sh builds a Plymouth
//! theme from. Frames are scaled down and capped, because Plymouth copies
//! them into the initramfs that loads on every boot.

use image::codecs::gif::GifDecoder;
use image::imageops::FilterType;
use image::{AnimationDecoder, DynamicImage};
use std::fs::File;
use std::io::BufReader;
use std::path::PathBuf;

const MAX_SIDE: u32 = 480;
const MAX_FRAMES: usize = 300;

pub struct Frames {
    pub dir: PathBuf,
    pub count: usize,
    pub fps: u32,
}

pub fn gif_to_frames(path: &str) -> Result<Frames, String> {
    let file = File::open(path).map_err(|e| format!("can't open {path}: {e}"))?;
    let decoder = GifDecoder::new(BufReader::new(file)).map_err(|e| format!("not a GIF: {e}"))?;
    let frames = decoder.into_frames().collect_frames().map_err(|e| format!("bad GIF: {e}"))?;
    if frames.is_empty() {
        return Err("the GIF has no frames".into());
    }
    if frames.len() > MAX_FRAMES {
        return Err(format!("{} frames is too many (max {MAX_FRAMES})", frames.len()));
    }

    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_nanos());
    let dir = std::env::temp_dir().join(format!("spellfree-frames-{}-{nanos}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;

    let mut total_ms = 0u64;
    for (i, frame) in frames.iter().enumerate() {
        let (num, den) = frame.delay().numer_denom_ms();
        // Browsers treat 0-10 ms delays as 100 ms; do the same.
        let ms = num.checked_div(den).map_or(100, |v| v.max(1) as u64);
        total_ms += if ms <= 10 { 100 } else { ms };

        let mut img = DynamicImage::ImageRgba8(frame.buffer().clone());
        if img.width() > MAX_SIDE || img.height() > MAX_SIDE {
            img = img.resize(MAX_SIDE, MAX_SIDE, FilterType::Lanczos3);
        }
        img.save(dir.join(format!("frame-{i:04}.png"))).map_err(|e| e.to_string())?;
    }
    let avg = total_ms as f64 / frames.len() as f64;
    let fps = (1000.0 / avg).round().clamp(1.0, 50.0) as u32;
    Ok(Frames { dir, count: frames.len(), fps })
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::codecs::gif::{GifEncoder, Repeat};
    use image::{Delay, Frame, Rgba, RgbaImage};

    #[test]
    fn converts_and_scales_a_gif() {
        let path = std::env::temp_dir().join(format!("spellfree-test-{}.gif", std::process::id()));
        {
            let mut enc = GifEncoder::new(File::create(&path).unwrap());
            enc.set_repeat(Repeat::Infinite).unwrap();
            for c in [0u8, 255] {
                let img = RgbaImage::from_pixel(960, 600, Rgba([c, 0, 0, 255]));
                enc.encode_frame(Frame::from_parts(img, 0, 0, Delay::from_numer_denom_ms(80, 1))).unwrap();
            }
        }
        let f = gif_to_frames(path.to_str().unwrap()).unwrap();
        assert_eq!(f.count, 2);
        assert!((12..=13).contains(&f.fps), "fps {}", f.fps);
        let first = image::open(f.dir.join("frame-0000.png")).unwrap();
        assert_eq!((first.width(), first.height()), (480, 300));
        std::fs::remove_dir_all(&f.dir).ok();
        std::fs::remove_file(&path).ok();
    }

    /// Runs against a real GIF when SPELLFREE_TEST_GIF points at one.
    #[test]
    fn converts_real_gif_if_given() {
        let Ok(p) = std::env::var("SPELLFREE_TEST_GIF") else { return };
        let f = gif_to_frames(&p).unwrap();
        println!("{} frames at {} fps in {}", f.count, f.fps, f.dir.display());
        assert!(f.count > 0);
    }
}
