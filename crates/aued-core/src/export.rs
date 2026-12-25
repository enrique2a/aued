//! A document as one HTML page, to share or print: its text as written
//! (each line, its spaces kept, long ones wrapped) and the images its
//! image lines show (see [`crate::images`]) inside the page, so the file
//! is all there is to send. A browser's Print ▸ Save as PDF makes a PDF
//! of it.
//!
//! An encrypted document's images are decrypted into it: the page is
//! never encrypted.

use crate::images::ImageReader;

/// What a page is made of, read from a tab: it holds all it needs (its
/// images are read only by [`HtmlExport::render`]), so it can be made
/// on another thread.
pub struct HtmlExport {
    title: String,
    lines: Vec<(String, Option<ImageReader>)>,
}

/// A run of text lines, or an image, in the page.
enum Part {
    Text(Vec<String>),
    Image { mime: &'static str, bytes: Vec<u8> },
}

impl HtmlExport {
    /// A page titled `title` with `lines`, each with what reads its image
    /// if it is an image line.
    pub(crate) fn new(title: String, lines: Vec<(String, Option<ImageReader>)>) -> Self {
        Self { title, lines }
    }

    /// The page, as UTF-8 bytes. An image that can't be read, opened or
    /// isn't a kind a browser shows stays as its line's text.
    pub fn render(&self) -> Vec<u8> {
        let mut parts: Vec<Part> = Vec::new();
        for (line, reader) in &self.lines {
            let image = reader
                .as_ref()
                .and_then(|r| r.read().ok())
                .and_then(|bytes| Some((image_mime(&bytes)?, bytes)));
            match image {
                Some((mime, bytes)) => parts.push(Part::Image { mime, bytes }),
                None => match parts.last_mut() {
                    Some(Part::Text(lines)) => lines.push(line.clone()),
                    _ => parts.push(Part::Text(vec![line.clone()])),
                },
            }
        }
        let mut out = String::new();
        out.push_str("<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n");
        out.push_str("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n");
        out.push_str(&format!("<title>{}</title>\n", escape(&self.title)));
        out.push_str(STYLE);
        out.push_str("</head>\n<body>\n");
        for part in &parts {
            match part {
                Part::Text(lines) => {
                    out.push_str("<pre>");
                    out.push_str(&escape(&lines.join("\n")));
                    out.push_str("\n</pre>\n");
                }
                Part::Image { mime, bytes } => {
                    out.push_str(&format!("<img alt=\"\" src=\"data:{mime};base64,"));
                    out.push_str(&base64(bytes));
                    out.push_str("\">\n");
                }
            }
        }
        out.push_str("</body>\n</html>\n");
        out.into_bytes()
    }
}

/// The page's look: the text as in the editor, in a monospace font with
/// its spaces kept; images fitted to the width, and not split across
/// printed pages.
const STYLE: &str = "<style>
body { margin: 2em auto; max-width: 60em; padding: 0 1em; }
pre { margin: 0; font-family: ui-monospace, 'Cascadia Mono', 'DejaVu Sans Mono', \
'Noto Sans Mono CJK SC', monospace; white-space: pre-wrap; overflow-wrap: anywhere; }
img { display: block; max-width: 100%; height: auto; margin: 0.25em 0; \
break-inside: avoid; page-break-inside: avoid; }
@media print { body { margin: 0; max-width: none; padding: 0; } }
</style>
";

/// `text` safe inside HTML text and attribute values.
fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            '\r' => {}
            c => out.push(c),
        }
    }
    out
}

/// The kind of image `bytes` are, from their first bytes, if a browser
/// shows it.
fn image_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Some("image/jpeg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("image/gif")
    } else if bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP" {
        Some("image/webp")
    } else if bytes.starts_with(b"BM") {
        Some("image/bmp")
    } else {
        None
    }
}

/// `bytes` in standard base64, padded.
pub(crate) fn base64(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b = [
            chunk[0],
            chunk.get(1).copied().unwrap_or(0),
            chunk.get(2).copied().unwrap_or(0),
        ];
        let n = (u32::from(b[0]) << 16) | (u32::from(b[1]) << 8) | u32::from(b[2]);
        for i in 0..4 {
            if i <= chunk.len() {
                out.push(ALPHABET[(n >> (18 - 6 * i) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn base64_as_the_standard_writes_it() {
        for (plain, coded) in [
            ("", ""),
            ("f", "Zg=="),
            ("fo", "Zm8="),
            ("foo", "Zm9v"),
            ("foob", "Zm9vYg=="),
            ("fooba", "Zm9vYmE="),
            ("foobar", "Zm9vYmFy"),
        ] {
            assert_eq!(base64(plain.as_bytes()), coded, "{plain:?}");
        }
        assert_eq!(base64(&[0xff, 0xfe, 0x00]), "//4A");
    }

    #[test]
    fn images_are_known_by_their_first_bytes() {
        assert_eq!(image_mime(b"\x89PNG\r\n\x1a\nrest"), Some("image/png"));
        assert_eq!(image_mime(&[0xff, 0xd8, 0xff, 0xe0]), Some("image/jpeg"));
        assert_eq!(image_mime(b"GIF89a.."), Some("image/gif"));
        assert_eq!(image_mime(b"RIFF\0\0\0\0WEBPVP8 "), Some("image/webp"));
        assert_eq!(image_mime(b"BM...."), Some("image/bmp"));
        assert_eq!(image_mime(b"<svg>"), None);
        assert_eq!(image_mime(b"RIFF\0\0\0\0WAVE"), None);
    }

    #[test]
    fn text_is_escaped_and_kept_as_written() {
        let page = HtmlExport::new(
            "a <b> & \"c\"".into(),
            vec![
                ("if a < b && c > d {".into(), None),
                ("    'x'\r".into(), None),
                (String::new(), None),
                ("中文，没有空格".into(), None),
            ],
        );
        let html = String::from_utf8(page.render()).unwrap();
        assert!(html.contains("<title>a &lt;b&gt; &amp; &quot;c&quot;</title>"));
        assert!(html.contains(
            "<pre>if a &lt; b &amp;&amp; c &gt; d {\n    &#39;x&#39;\n\n中文，没有空格\n</pre>"
        ));
        assert!(html.contains("<meta charset=\"utf-8\">"));
        assert_eq!(html.matches("<pre>").count(), 1, "one run of text");
    }
}
