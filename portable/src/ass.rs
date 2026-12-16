use anyhow::{Context, Result, bail, ensure};
use std::ffi::{CString, c_int, c_void};
use std::path::Path;
use std::ptr::NonNull;

#[repr(C)]
struct Image {
    w: c_int,
    h: c_int,
    stride: c_int,
    bitmap: *const u8,
    color: u32,
    x: c_int,
    y: c_int,
    next: *const Image,
    kind: c_int,
}

unsafe extern "C" {
    fn pt_ass_library_available(library: *const std::ffi::c_char) -> c_int;
    fn pt_ass_open_memory(
        library: *const std::ffi::c_char,
        script: *const u8,
        length: usize,
        width: c_int,
        height: c_int,
        font: *const u8,
        font_length: usize,
    ) -> *mut c_void;
    fn pt_ass_frame(ass: *mut c_void, milliseconds: i64, changed: *mut c_int) -> *const Image;
    fn pt_ass_close(ass: *mut c_void);
}

pub struct Ass(NonNull<c_void>);

pub struct Mask<'a>(&'a Image);
impl Mask<'_> {
    pub fn width(&self) -> u32 {
        self.0.w as u32
    }
    pub fn height(&self) -> u32 {
        self.0.h as u32
    }
    pub fn x(&self) -> i32 {
        self.0.x
    }
    pub fn y(&self) -> i32 {
        self.0.y
    }
    pub fn kind(&self) -> i32 {
        self.0.kind
    }
    pub fn color(&self) -> [f32; 4] {
        let v = self.0.color;
        [
            (v >> 24) as u8 as f32 / 255.,
            (v >> 16) as u8 as f32 / 255.,
            (v >> 8) as u8 as f32 / 255.,
            (255 - v as u8) as f32 / 255.,
        ]
    }
    pub fn row(&self, y: u32) -> &[u8] {
        assert!(y < self.height());
        // libass owns the image through this borrow of Ass. Its last row is
        // only w bytes long regardless of stride.
        unsafe {
            std::slice::from_raw_parts(
                self.0.bitmap.add(y as usize * self.0.stride as usize),
                self.width() as usize,
            )
        }
    }
}

impl Ass {
    pub fn open(path: &Path, width: u32, height: u32) -> Result<Self> {
        ensure!(
            path.metadata()?.len() <= 64 * 1024 * 1024,
            "ASS file exceeds 64 MiB."
        );
        let script = std::fs::read(path)?;
        let font = if let Some(path) = std::env::var_os("PROTOKE_RENDER_FONT") {
            let path = Path::new(&path);
            ensure!(
                path.metadata()?.len() <= 16 * 1024 * 1024,
                "Fixture font is too large."
            );
            std::fs::read(path)?
        } else {
            Vec::new()
        };
        for candidate in candidates() {
            let library = CString::new(candidate)?;
            let ptr = unsafe {
                pt_ass_open_memory(
                    library.as_ptr(),
                    script.as_ptr(),
                    script.len(),
                    width as i32,
                    height as i32,
                    if font.is_empty() {
                        std::ptr::null()
                    } else {
                        font.as_ptr()
                    },
                    font.len(),
                )
            };
            if let Some(value) = NonNull::new(ptr) {
                return Ok(Self(value));
            }
        }
        bail!(
            "Could not open {} with libass. Install libass or set PROTOKE_LIBASS to its library path.",
            path.display()
        )
    }

    pub fn frame(&mut self, time: i64) -> Result<(i32, Vec<Mask<'_>>)> {
        let mut changed = 0;
        let mut ptr = unsafe { pt_ass_frame(self.0.as_ptr(), time / 1000, &mut changed) };
        let mut output = Vec::new();
        while let Some(img) = unsafe { ptr.as_ref() } {
            ptr = img.next;
            if img.w <= 0 || img.h <= 0 || img.bitmap.is_null() {
                continue;
            }
            ensure!(
                img.stride >= img.w && img.w <= 4096 && img.h <= 4096 && output.len() < 4096,
                "libass returned a mask outside the coverage budget."
            );
            output.push(Mask(img));
        }
        Ok((changed, output))
    }
}
impl Drop for Ass {
    fn drop(&mut self) {
        unsafe {
            pt_ass_close(self.0.as_ptr());
        }
    }
}

fn candidates() -> Vec<String> {
    if let Ok(path) = std::env::var("PROTOKE_LIBASS") {
        return vec![path];
    }
    if cfg!(target_os = "macos") {
        return [
            "/opt/homebrew/opt/libass/lib/libass.9.dylib",
            "/usr/local/opt/libass/lib/libass.9.dylib",
        ]
        .map(str::to_owned)
        .to_vec();
    }
    if cfg!(target_os = "windows") {
        let local = std::env::current_exe()
            .ok()
            .and_then(|path| path.parent().map(|p| p.join("libass-9.dll")));
        return local
            .and_then(|path| path.into_os_string().into_string().ok())
            .into_iter()
            .chain(std::iter::once("libass-9.dll".to_owned()))
            .collect();
    }
    vec!["libass.so.9".to_owned(), "libass.so".to_owned()]
}

pub fn available() -> bool {
    candidates()
        .into_iter()
        .filter_map(|s| CString::new(s).ok())
        .any(|path| unsafe { pt_ass_library_available(path.as_ptr()) } != 0)
}

pub fn open_track(path: &Path, width: u32, height: u32) -> Result<Ass> {
    Ass::open(path, width, height).with_context(|| format!("Opening ASS asset {}", path.display()))
}
