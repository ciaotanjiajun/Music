// _aa_test.rs —— 逐像素透明渲染管线独立验证（用完即删）。
// 1) 复刻 float_lyric.rs 的 create_dib32 / draw_scene / alpha 合成数学；
// 2) 合成到棋盘格底并存 BMP 供目检边缘平滑度；
// 3) 统计「预乘不变量」violation（rgb 通道不得大于 alpha，否则亮边）；
// 4) 真实建 WS_EX_LAYERED 窗口跑一次 UpdateLayeredWindow，检查返回值。
#![allow(non_snake_case)]
use std::os::raw::{c_int, c_void};
use std::sync::atomic::{AtomicU32, Ordering};

type HWND = *mut c_void;
type HINSTANCE = *mut c_void;
type HDC = *mut c_void;
type HBRUSH = *mut c_void;
type HFONT = *mut c_void;
type HGDIOBJ = *mut c_void;
type HICON = *mut c_void;
type HCURSOR = *mut c_void;
type HMENU = *mut c_void;
type HBITMAP = *mut c_void;
type LRESULT = isize;
type WPARAM = usize;
type LPARAM = isize;
type ATOM = u16;
type WNDPROC = Option<unsafe extern "system" fn(HWND, u32, WPARAM, LPARAM) -> LRESULT>;

#[repr(C)]
#[derive(Clone, Copy)]
struct RECT { left: c_int, top: c_int, right: c_int, bottom: c_int }
#[repr(C)]
#[derive(Clone, Copy)]
struct POINT { x: c_int, y: c_int }
#[repr(C)]
#[derive(Clone, Copy)]
struct SIZE { cx: c_int, cy: c_int }
#[repr(C)]
struct BITMAPINFOHEADER {
    bi_size: u32, bi_width: c_int, bi_height: c_int, bi_planes: u16, bi_bit_count: u16,
    bi_compression: u32, bi_size_image: u32, bi_x_pels_per_meter: c_int,
    bi_y_pels_per_meter: c_int, bi_clr_used: u32, bi_clr_important: u32,
}
#[repr(C)]
struct BITMAPINFO { bmi_header: BITMAPINFOHEADER, bmi_colors: [u32; 1] }
#[repr(C)]
#[derive(Clone, Copy)]
struct BLENDFUNCTION { blend_op: u8, blend_flags: u8, source_constant_alpha: u8, alpha_format: u8 }
#[repr(C)]
struct WNDCLASSEXW {
    cbSize: u32, style: u32, lpfnWndProc: WNDPROC, cbClsExtra: c_int, cbWndExtra: c_int,
    hInstance: HINSTANCE, hIcon: HICON, hCursor: HCURSOR, hbrBackground: HBRUSH,
    lpszMenuName: *const u16, lpszClassName: *const u16, hIconSm: HICON,
}

#[link(name = "user32")]
extern "system" {
    fn GetDC(hwnd: HWND) -> HDC;
    fn ReleaseDC(hwnd: HWND, hdc: HDC) -> c_int;
    fn UpdateLayeredWindow(
        hwnd: HWND, hdc_dst: HDC, ppt_dst: *const POINT, psize: *const SIZE,
        hdc_src: HDC, ppt_src: *const POINT, key: u32, pblend: *const BLENDFUNCTION, flags: u32,
    ) -> c_int;
    fn RegisterClassExW(cls: *const WNDCLASSEXW) -> ATOM;
    fn CreateWindowExW(
        ex: u32, cls: *const u16, name: *const u16, style: u32, x: c_int, y: c_int,
        w: c_int, h: c_int, parent: HWND, menu: HMENU, inst: HINSTANCE, param: *mut c_void,
    ) -> HWND;
    fn DefWindowProcW(hwnd: HWND, msg: u32, wParam: WPARAM, lParam: LPARAM) -> LRESULT;
    fn LoadCursorW(inst: HINSTANCE, name: *const u16) -> HCURSOR;
}
#[link(name = "gdi32")]
extern "system" {
    fn CreateSolidBrush(color: u32) -> HBRUSH;
    fn CreatePen(style: c_int, width: c_int, color: u32) -> HGDIOBJ;
    fn SelectObject(hdc: HDC, obj: HGDIOBJ) -> HGDIOBJ;
    fn DeleteObject(obj: HGDIOBJ) -> c_int;
    fn SetBkMode(hdc: HDC, mode: c_int) -> c_int;
    fn SetTextColor(hdc: HDC, color: u32) -> u32;
    fn CreateFontW(
        h: c_int, w: c_int, esc: c_int, ori: c_int, weight: c_int, italic: u32, underline: u32,
        strike: u32, charset: u32, out_prec: u32, clip_prec: u32, quality: u32, pitch: u32,
        face: *const u16,
    ) -> HFONT;
    fn DrawTextW(hdc: HDC, text: *mut u16, count: c_int, rc: *mut RECT, format: u32) -> c_int;
    fn GetTextExtentPoint32W(hdc: HDC, s: *const u16, count: c_int, psiz: *mut SIZE) -> c_int;
    fn IntersectClipRect(hdc: HDC, l: c_int, t: c_int, r: c_int, b: c_int) -> c_int;
    fn SaveDC(hdc: HDC) -> c_int;
    fn RestoreDC(hdc: HDC, saved: c_int) -> c_int;
    fn CreateCompatibleDC(hdc: HDC) -> HDC;
    fn DeleteDC(hdc: HDC) -> c_int;
    fn RoundRect(hdc: HDC, l: c_int, t: c_int, r: c_int, b: c_int, ew: c_int, eh: c_int) -> c_int;
    fn CreateDIBSection(
        hdc: HDC, pbmi: *const BITMAPINFO, usage: u32, ppv_bits: *mut *mut c_void,
        section: *mut c_void, offset: u32,
    ) -> HBITMAP;
}
#[link(name = "kernel32")]
extern "system" {
    fn GetModuleHandleW(name: *const u16) -> HINSTANCE;
}

const WS_POPUP: u32 = 0x8000_0000;
const WS_EX_LAYERED: u32 = 0x0008_0000;
const TRANSPARENT: c_int = 1;
const FW_SEMIBOLD: c_int = 600;
const ANTIALIASED_QUALITY: u32 = 4;
const DEFAULT_CHARSET: u32 = 1;
const AC_SRC_OVER: u8 = 0;
const AC_SRC_ALPHA: u8 = 1;
const ULW_ALPHA: u32 = 0x0000_0002;
const DT_CENTER: u32 = 0x0001;
const DT_SINGLELINE: u32 = 0x0020;
const DT_VCENTER: u32 = 0x0004;
const DT_END_ELLIPSIS: u32 = 0x8000;
const TB_STRIP_H: c_int = 34;

const fn rgb(r: u32, g: u32, b: u32) -> u32 { r | (g << 8) | (b << 16) }

#[derive(Clone)]
struct Texts { main: String, sub: String }
#[derive(Clone, Copy)]
struct Config {
    font_size: c_int, opacity: c_int, show_sub: c_int, on_top: c_int, style: c_int,
    weight: c_int, base_color: u32, hi_color: u32, sub_color: u32,
}

static HOVERED: AtomicU32 = AtomicU32::new(0); // 测试中工具条恒隐藏

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn bold_offsets(weight: c_int) -> Vec<(c_int, c_int)> {
    let w = weight.clamp(0, 4);
    let half = w / 2;
    let mut v = Vec::with_capacity(((w + 1) * (w + 1)) as usize);
    for dy in 0..=w {
        for dx in 0..=w {
            v.push((dx - half, dy - half));
        }
    }
    v
}

unsafe fn create_dib32(hdc: HDC, w: c_int, h: c_int) -> (HDC, HBITMAP, HGDIOBJ, *mut u8) {
    let mem = CreateCompatibleDC(hdc);
    let bi = BITMAPINFO {
        bmi_header: BITMAPINFOHEADER {
            bi_size: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            bi_width: w,
            bi_height: -h,
            bi_planes: 1,
            bi_bit_count: 32,
            bi_compression: 0,
            bi_size_image: (w as u32) * (h as u32) * 4,
            bi_x_pels_per_meter: 0,
            bi_y_pels_per_meter: 0,
            bi_clr_used: 0,
            bi_clr_important: 0,
        },
        bmi_colors: [0u32; 1],
    };
    let mut bits: *mut c_void = std::ptr::null_mut();
    let bmp = CreateDIBSection(mem, &bi, 0, &mut bits, std::ptr::null_mut(), 0);
    let old = SelectObject(mem, bmp);
    (mem, bmp, old, bits as *mut u8)
}

// ---- 与 float_lyric.rs 的 draw_scene 相同的绘制逻辑（工具条恒隐藏） ----
unsafe fn draw_scene(hdc: HDC, rc: &RECT, white: bool, cfg: &Config, texts: &Texts, prog: f32) {
    let col = |c: u32| if white { rgb(255, 255, 255) } else { c };
    let card_top = TB_STRIP_H;
    SetBkMode(hdc, TRANSPARENT);

    let face = wide("Microsoft YaHei UI");

    let show_sub = cfg.show_sub != 0 && cfg.style != 0;
    let base = cfg.font_size.max(12);
    let main_px = if cfg.style == 2 { base * 130 / 100 } else { base * 115 / 100 };
    let sub_px = (base * 62 / 100).max(11);

    let font_main = CreateFontW(
        -main_px, 0, 0, 0, 400, 0, 0, 0, DEFAULT_CHARSET, 0, 0, ANTIALIASED_QUALITY, 0, face.as_ptr(),
    );
    let font_sub = CreateFontW(
        -sub_px, 0, 0, 0, 400, 0, 0, 0, DEFAULT_CHARSET, 0, 0, ANTIALIASED_QUALITY, 0, face.as_ptr(),
    );

    let fmt = DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS;
    let mut main_text: Vec<u16> = wide(&texts.main);
    let mut sub_text: Vec<u16> = wide(&texts.sub);

    let card_bot = rc.bottom;
    let (main_top, main_bot, sub_top, sub_bot) = if show_sub {
        (
            card_top + 6,
            card_top + (card_bot - card_top) * 60 / 100,
            card_top + (card_bot - card_top) * 56 / 100,
            card_bot - 6,
        )
    } else {
        (card_top + 4, card_bot - 4, 0, 0)
    };

    let rc_main = RECT {
        left: rc.left + 18, top: main_top, right: rc.right - 18, bottom: main_bot,
    };

    let old_font = SelectObject(hdc, font_main);

    let mut sz = SIZE { cx: 0, cy: 0 };
    let n = main_text.len() as c_int - 1;
    GetTextExtentPoint32W(hdc, main_text.as_ptr(), n, &mut sz);
    let text_x = rc_main.left + ((rc_main.right - rc_main.left) - sz.cx) / 2;

    let base_fill = cfg.base_color;
    let sung = if prog > 0.0 && sz.cx > 0 { (sz.cx as f32 * prog) as c_int } else { 0 };
    let bold_main = bold_offsets(cfg.weight);
    let bold_sub = bold_offsets((cfg.weight - 1).max(0));
    for &(dx, dy) in bold_main.iter() {
        let mut r = rc_main;
        r.left += dx; r.right += dx; r.top += dy; r.bottom += dy;
        if sung > 0 {
            let saved = SaveDC(hdc);
            IntersectClipRect(hdc, text_x, main_top, text_x + sung, main_bot);
            SetTextColor(hdc, col(cfg.hi_color));
            DrawTextW(hdc, main_text.as_mut_ptr(), n, &mut r, fmt);
            RestoreDC(hdc, saved);
        }
        if sung < sz.cx {
            let saved = SaveDC(hdc);
            IntersectClipRect(hdc, text_x + sung, main_top, text_x + sz.cx, main_bot);
            SetTextColor(hdc, col(base_fill));
            DrawTextW(hdc, main_text.as_mut_ptr(), n, &mut r, fmt);
            RestoreDC(hdc, saved);
        }
    }

    if show_sub {
        let rc_sub = RECT {
            left: rc.left + 18, top: sub_top, right: rc.right - 18, bottom: sub_bot,
        };
        SelectObject(hdc, font_sub);
        SetBkMode(hdc, TRANSPARENT);
        SetTextColor(hdc, col(cfg.sub_color));
        for &(dx, dy) in bold_sub.iter() {
            let mut r = rc_sub;
            r.left += dx; r.right += dx; r.top += dy; r.bottom += dy;
            DrawTextW(hdc, sub_text.as_mut_ptr(), sub_text.len() as c_int - 1, &mut r, fmt);
        }
    }
    // 工具条（HOVERED=0 恒隐藏）——保留同一机制验证：亮起时白色蒙版同样工作。
    if HOVERED.load(Ordering::SeqCst) != 0 {
        let tb_face = wide("Segoe UI");
        let font_tb = CreateFontW(
            -15, 0, 0, 0, FW_SEMIBOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, ANTIALIASED_QUALITY, 0,
            tb_face.as_ptr(),
        );
        let old_tb = SelectObject(hdc, font_tb);
        let r = RECT { left: 4, top: 4, right: 60, bottom: 30 };
        let bg = CreateSolidBrush(col(rgb(42, 38, 54)));
        let pen = CreatePen(0, 1, col(rgb(92, 86, 112)));
        let op = SelectObject(hdc, pen);
        let ob = SelectObject(hdc, bg);
        RoundRect(hdc, r.left, r.top, r.right, r.bottom, 8, 8);
        SelectObject(hdc, ob);
        SelectObject(hdc, op);
        DeleteObject(pen);
        DeleteObject(bg);
        SelectObject(hdc, old_tb);
        DeleteObject(font_tb);
    }

    SelectObject(hdc, old_font);
    DeleteObject(font_main);
    DeleteObject(font_sub);
}
// ---- end mirror ----

fn write_bmp_rgb(path: &str, w: i32, h: i32, rgbx: &[u8]) {
    // rgbx: top-down, 4 bytes/px (B,G,R,X 有效)，输出 24bit BMP（底向上）
    let row_pad = (4 - (w * 3) % 4) % 4;
    let img_size: u32 = ((w * 3 + row_pad) * h) as u32;
    let mut out: Vec<u8> = Vec::new();
    out.extend_from_slice(b"BM");
    out.extend_from_slice(&(54u32 + img_size).to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes());
    out.extend_from_slice(&54u32.to_le_bytes());
    out.extend_from_slice(&40u32.to_le_bytes());
    out.extend_from_slice(&w.to_le_bytes());
    out.extend_from_slice(&h.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&24u16.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes()); // BI_RGB
    out.extend_from_slice(&img_size.to_le_bytes());
    out.extend_from_slice(&0i32.to_le_bytes());
    out.extend_from_slice(&0i32.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes());
    for y in (0..h).rev() {
        for x in 0..w {
            let o = ((y * w + x) * 4) as usize;
            out.push(rgbx[o]);     // B
            out.push(rgbx[o + 1]); // G
            out.push(rgbx[o + 2]); // R
        }
        for _ in 0..row_pad { out.push(0); }
    }
    std::fs::write(path, out).unwrap();
}

unsafe extern "system" fn wnd_proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    DefWindowProcW(hwnd, msg, w, l)
}

fn main() {
    unsafe {
        let cfg = Config {
            font_size: 22, opacity: 100, show_sub: 1, on_top: 1, style: 1, weight: 2,
            base_color: rgb(85, 85, 95),
            hi_color: rgb(245, 243, 250),
            sub_color: rgb(142, 142, 152),
        };
        let texts = Texts {
            main: "嫌い、嫌い、でも、、、、、好き♡".to_string(),
            sub: "制作人：柿崎ユウタ".to_string(),
        };
        let prog = 0.55f32;
        let w = 880;
        let h = 116 + TB_STRIP_H;

        let screen_dc = GetDC(std::ptr::null_mut());
        let (c_dc, c_bmp, c_old, c_bits) = create_dib32(screen_dc, w, h);
        let (m_dc, m_bmp, m_old, m_bits) = create_dib32(screen_dc, w, h);
        assert!(!c_bits.is_null() && !m_bits.is_null(), "DIB 创建失败");
        let nbytes = (w * h * 4) as usize;
        std::ptr::write_bytes(c_bits, 0, nbytes);
        std::ptr::write_bytes(m_bits, 0, nbytes);
        let rc = RECT { left: 0, top: 0, right: w, bottom: h };
        draw_scene(c_dc, &rc, false, &cfg, &texts, prog);
        draw_scene(m_dc, &rc, true, &cfg, &texts, prog);

        // alpha 合成 + 预乘不变量统计
        let px = (w * h) as usize;
        let (mut edge, mut viol, mut maxi) = (0usize, 0usize, 0i32);
        for i in 0..px {
            let o = i * 4;
            let b = *m_bits.add(o);
            let g = *m_bits.add(o + 1);
            let r = *m_bits.add(o + 2);
            let a = b.max(g).max(r);
            *c_bits.add(o + 3) = a;
            if a > 0 && a < 255 { edge += 1; }
            if a > 0 {
                let mx = (*c_bits.add(o)).max(*c_bits.add(o + 1)).max(*c_bits.add(o + 2)) as i32;
                if mx > a as i32 + 2 { viol += 1; }
                if mx > maxi { maxi = mx; }
            }
        }
        println!("edge_pixels(0<a<255) = {}  [越大越平滑]", edge);
        println!("premultiply_violations(rgb>a+2) = {}  [必须为 0]", viol);

        // 棋盘格合成目检图
        let mut comp = vec![0u8; nbytes];
        for y in 0..h {
            for x in 0..w {
                let o = ((y * w + x) * 4) as usize;
                let a = (*c_bits.add(o + 3)) as u32;
                let chk = if ((x / 12) + (y / 12)) % 2 == 0 { 235u32 } else { 150u32 };
                for k in 0..3 {
                    let v = (*c_bits.add(o + k)) as u32 + (chk * (255 - a)) / 255;
                    comp[o + k] = v.min(255) as u8;
                }
            }
        }
        write_bmp_rgb("_aa_test.bmp", w, h, &comp);
        println!("BMP saved: _aa_test.bmp");

        // 真窗口 + UpdateLayeredWindow 返回值验证
        let inst = GetModuleHandleW(std::ptr::null());
        let cls = wide("AaTestWnd");
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32, style: 0,
            lpfnWndProc: Some(wnd_proc), cbClsExtra: 0, cbWndExtra: 0,
            hInstance: inst, hIcon: std::ptr::null_mut(),
            hCursor: LoadCursorW(std::ptr::null_mut(), 32512 as *const u16),
            hbrBackground: std::ptr::null_mut(), lpszMenuName: std::ptr::null(),
            lpszClassName: cls.as_ptr(), hIconSm: std::ptr::null_mut(),
        };
        RegisterClassExW(&wc);
        let title = wide("aa test");
        let hwnd = CreateWindowExW(
            WS_EX_LAYERED, cls.as_ptr(), title.as_ptr(), WS_POPUP,
            -3000, -3000, w, h,
            std::ptr::null_mut(), std::ptr::null_mut(), inst, std::ptr::null_mut(),
        );
        assert!(!hwnd.is_null(), "窗口创建失败");
        let dc2 = GetDC(hwnd);
        let dst = POINT { x: -3000, y: -3000 };
        let sz = SIZE { cx: w, cy: h };
        let src = POINT { x: 0, y: 0 };
        let bf = BLENDFUNCTION {
            blend_op: AC_SRC_OVER, blend_flags: 0,
            source_constant_alpha: 255, alpha_format: AC_SRC_ALPHA,
        };
        let ok = UpdateLayeredWindow(hwnd, dc2, &dst, &sz, c_dc, &src, 0, &bf, ULW_ALPHA);
        println!("UpdateLayeredWindow return = {}  [非 0 即成功]", ok);

        SelectObject(c_dc, c_old); DeleteObject(c_bmp); DeleteDC(c_dc);
        SelectObject(m_dc, m_old); DeleteObject(m_bmp); DeleteDC(m_dc);
        ReleaseDC(std::ptr::null_mut(), screen_dc);
    }
}
