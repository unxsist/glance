//! The screen mirror's picture where the window cannot share the screen
//! itself: on macOS the system web view has no `getDisplayMedia`, so the
//! app takes the main display with CoreGraphics and hands the page a
//! picture already scaled to the board (RGBA, letterboxed in black). Linux
//! and Windows share through the page and never call this.
//!
//! macOS asks for the Screen Recording permission the first time; until it
//! is given (and Glance restarted, as macOS wants), this says so instead.

use tauri::ipc::Response;

#[tauri::command]
pub fn capture_display(width: u32, height: u32) -> Result<Response, String> {
    if width == 0 || height == 0 || width > 1280 || height > 960 {
        return Err("the picture is between 1x1 and 1280x960".into());
    }
    imp::capture(width as usize, height as usize).map(Response::new)
}

#[cfg(target_os = "macos")]
mod imp {
    use std::ffi::c_void;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGPoint {
        x: f64,
        y: f64,
    }
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGSize {
        width: f64,
        height: f64,
    }
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGRect {
        origin: CGPoint,
        size: CGSize,
    }

    type Ref = *mut c_void;

    // kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big: R, G, B, then a byte left alone.
    const RGBX: u32 = 5 | (4 << 12);
    const HIGH_QUALITY: i32 = 3;

    #[link(name = "CoreGraphics", kind = "framework")]
    extern "C" {
        fn CGPreflightScreenCaptureAccess() -> bool;
        fn CGRequestScreenCaptureAccess() -> bool;
        fn CGMainDisplayID() -> u32;
        fn CGDisplayCreateImage(display: u32) -> Ref;
        fn CGImageGetWidth(image: Ref) -> usize;
        fn CGImageGetHeight(image: Ref) -> usize;
        fn CGImageRelease(image: Ref);
        fn CGColorSpaceCreateDeviceRGB() -> Ref;
        fn CGColorSpaceRelease(space: Ref);
        fn CGBitmapContextCreate(
            data: *mut c_void,
            width: usize,
            height: usize,
            bits_per_component: usize,
            bytes_per_row: usize,
            space: Ref,
            info: u32,
        ) -> Ref;
        fn CGContextSetInterpolationQuality(context: Ref, quality: i32);
        fn CGContextDrawImage(context: Ref, rect: CGRect, image: Ref);
        fn CGContextRelease(context: Ref);
    }

    pub fn capture(w: usize, h: usize) -> Result<Vec<u8>, String> {
        // SAFETY: plain CoreGraphics calls; every object made here is released
        // here, and the bitmap context draws only into `pixels`, which outlives it.
        unsafe {
            if !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess();
                return Err("Glance needs the Screen Recording permission: System Settings, Privacy & Security, Screen Recording. macOS applies it after Glance restarts.".into());
            }
            let image = CGDisplayCreateImage(CGMainDisplayID());
            if image.is_null() {
                return Err("macOS gave no picture of the display".into());
            }
            let (iw, ih) = (
                CGImageGetWidth(image) as f64,
                CGImageGetHeight(image) as f64,
            );
            let mut pixels = vec![0u8; w * h * 4];
            let space = CGColorSpaceCreateDeviceRGB();
            let context =
                CGBitmapContextCreate(pixels.as_mut_ptr().cast(), w, h, 8, w * 4, space, RGBX);
            CGColorSpaceRelease(space);
            if context.is_null() {
                CGImageRelease(image);
                return Err("cannot make a picture to draw into".into());
            }
            CGContextSetInterpolationQuality(context, HIGH_QUALITY);
            // The whole display, as large as fits, centred.
            let scale = (w as f64 / iw).min(h as f64 / ih);
            let (dw, dh) = (iw * scale, ih * scale);
            let rect = CGRect {
                origin: CGPoint {
                    x: (w as f64 - dw) / 2.0,
                    y: (h as f64 - dh) / 2.0,
                },
                size: CGSize {
                    width: dw,
                    height: dh,
                },
            };
            CGContextDrawImage(context, rect, image);
            CGContextRelease(context);
            CGImageRelease(image);
            for alpha in pixels.iter_mut().skip(3).step_by(4) {
                *alpha = 255;
            }
            Ok(pixels)
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod imp {
    pub fn capture(_w: usize, _h: usize) -> Result<Vec<u8>, String> {
        Err("this window shares the screen itself here".into())
    }
}
