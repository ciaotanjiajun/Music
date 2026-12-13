use std::process::Command;

thread_local! {
    static TL: std::cell::Cell<u32> = const { std::cell::Cell::new(5) };
}

fn main() {
    println!("A: println ok {}", 42i32);

    let mut v = vec![0u8; 1000];
    for i in 0..1000 {
        v[i] = (i % 251) as u8;
    }
    let w = v.clone();
    assert_eq!(v, w);
    println!("B: vec clone/eq ok");

    let s = String::from("hello 世界");
    let t = s.clone();
    assert_eq!(s, t);
    println!("C: string ok");

    let init = std::hint::black_box(5u32);
    let got = TL.with(|c| {
        c.set(init);
        c.get()
    });
    println!("D: thread_local set/get = {}", got);

    match Command::new(r"C:\Users\Admin\Downloads\dev_tools\rust\bin\rustc.exe")
        .arg("--version")
        .output()
    {
        Ok(o) => println!("E: spawn ok: {}", String::from_utf8_lossy(&o.stdout).trim()),
        Err(e) => println!("E: spawn FAIL: {:?}", e),
    }

    let r = std::panic::catch_unwind(|| {
        panic!("intentional panic {}", 7);
    });
    println!("F: catch ok, is_err={}", r.is_err());
    println!("ALL DONE");
}
