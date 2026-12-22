use pulldown_cmark::{html, Parser};

pub fn render(markdown: String) -> String {
    let mut output = String::new();
    html::push_html(&mut output, Parser::new(&markdown));
    output
}
