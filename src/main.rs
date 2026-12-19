use std::io::Write;

fn main() -> Result<(), std::io::Error> {
    let args: Vec<_> = std::env::args().collect();

    if args.len() != 3 {
        print_help();
    }

    let mode = args[1].to_lowercase();
    let path_str = &args[2];
    let file_path = std::path::PathBuf::from(path_str);
    let is_file = file_path.is_file();

    let (output_path, content) = if is_file {
        let mut temp = file_path.clone();
        let _ = temp.add_extension(format!(
            "{}.rawstr4c.txt",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis()
        ));
        let text = std::fs::read_to_string(&file_path)?
            .replace("\r\n", "\n")
            .replace("\r", "\n");
        (temp, text)
    } else {
        (std::path::PathBuf::new(), path_str.clone())
    };

    #[cfg(debug_assertions)]
    {
        dbg!(&mode, &path_str, &file_path, &is_file, &output_path);
    }

    if mode == "-e" || mode == "--encode" {
        pack(true, &content, &output_path)
    } else if mode == "-d" || mode == "--decode" {
        pack(false, &content, &output_path)
    } else {
        print_help();
    }
}

fn print_help() -> ! {
    println!("Cov content/file to rawstr4c format and in reverse.");
    println!("Version: {}", env!("CARGO_PKG_VERSION"));
    println!("USAGE:");
    println!("Decode: rawstr4c -d <file_path>/<string>");
    println!("Encode: rawstr4c -e <file_path>/<string>");
    std::process::exit(1);
}

fn pack(mode: bool, content: &str, out_path: &std::path::Path) -> Result<(), std::io::Error> {
    let output = if mode {
        encode(content)
    } else {
        decode(content)
    };

    if out_path.as_os_str().is_empty() {
        println!("{output}");
        Ok(())
    } else {
        std::fs::File::create_new(out_path)?.write_all(output.as_bytes())
    }
}

fn encode(s: impl AsRef<str>) -> String {
    s.as_ref()
        .as_bytes()
        .iter()
        .map(|b| format!("\\{:03o}", b))
        .collect::<Vec<String>>()
        .join("")
}

fn decode(s: impl AsRef<str>) -> String {
    let bytes: Vec<u8> = s
        .as_ref()
        .split('\\')
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .map(|part| u8::from_str_radix(part, 8).unwrap())
        .collect();
    String::from_utf8(bytes).unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_preserves_case_whitespace_and_utf8() {
        let raw = "Hello World!\n中文测试\t123";
        let encoded = encode(raw);
        assert_eq!(decode(&encoded), raw);
    }

    #[test]
    fn decode_tolerates_trailing_and_surrounding_whitespace() {
        let encoded = format!("  {}\r\n", encode("HelloWorld"));
        assert_eq!(decode(encoded), "HelloWorld");
    }
}
