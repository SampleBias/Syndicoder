//! Tool-call dialects embedded in the Cognitive Core GGUF chat templates.
//!
//! llama-server applies the template and sometimes returns structured
//! `tool_calls`. When it leaves the model's native text in `content`, the
//! harness parses only the dialect that template actually uses.

use serde_json::{Map, Value};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ToolDialect {
    #[default]
    Unknown,
    /// Qwen3.5: `<tool_call><function=name><parameter=key>value</parameter></function></tool_call>`.
    QwenXml,
    /// Lucy and Falcon: a JSON object inside `<tool_call>`…`</tool_call>`.
    JsonXml,
    /// Phi-4-mini: `<|tool_call|>[{name, arguments}]<|/tool_call|>`.
    Phi,
    /// Llama 3.2: `<|python_tag|>{"name", "parameters"}`.
    Llama,
    /// Gemma 4: `<|tool_call>call:name{key:<|"|>value<|"|>}<tool_call|>`.
    Gemma,
}

#[derive(Debug, PartialEq, Eq)]
pub struct ParsedToolCall {
    pub name: String,
    pub arguments: String,
}

#[derive(Debug, PartialEq, Eq)]
pub enum TextTools {
    Absent,
    Parsed {
        content: String,
        calls: Vec<ParsedToolCall>,
    },
    Rejected(String),
}

pub fn detect(template: &str) -> ToolDialect {
    if template.contains("<|tool_call>call:") && template.contains("<tool_call|>") {
        ToolDialect::Gemma
    } else if template.contains("<|tool_call|>") && template.contains("<|/tool_call|>") {
        ToolDialect::Phi
    } else if template.contains("<|python_tag|>") {
        ToolDialect::Llama
    } else if template.contains("<function=") && template.contains("</tool_call>") {
        ToolDialect::QwenXml
    } else if template.contains("<tool_call>") && template.contains("\"arguments\"") {
        ToolDialect::JsonXml
    } else {
        ToolDialect::Unknown
    }
}

pub fn from_hint(hint: &str) -> ToolDialect {
    match hint.trim().to_ascii_lowercase().as_str() {
        "qwen" | "qwenxml" | "xml" => ToolDialect::QwenXml,
        "gemma" | "gemma4" => ToolDialect::Gemma,
        "phi" => ToolDialect::Phi,
        "llama" | "python" => ToolDialect::Llama,
        "lucy" | "falcon" | "json" | "jsonxml" => ToolDialect::JsonXml,
        _ => ToolDialect::Unknown,
    }
}

pub fn stop_sequence(dialect: ToolDialect) -> Option<&'static str> {
    match dialect {
        ToolDialect::QwenXml | ToolDialect::JsonXml => Some("</tool_call>"),
        ToolDialect::Phi => Some("<|/tool_call|>"),
        ToolDialect::Gemma => Some("<tool_call|>"),
        ToolDialect::Llama | ToolDialect::Unknown => None,
    }
}

pub fn has_text_tool_markup(text: &str, dialect: ToolDialect) -> bool {
    match dialect {
        ToolDialect::Gemma => text.contains("<|tool_call"),
        ToolDialect::Phi => text.contains("<|tool_call|>"),
        ToolDialect::Llama => text.contains("<|python_tag|>"),
        ToolDialect::JsonXml => text.contains("<tool_call>"),
        ToolDialect::QwenXml | ToolDialect::Unknown => {
            text.contains("<tool_call>")
                || text.contains("<function=")
                || text.contains("<parameter=")
        }
    }
}

/// Hide an in-progress tool call from the streamed transcript.
pub fn tool_markup_display_prefix_len(text: &str, dialect: ToolDialect) -> usize {
    let markers: &[&str] = match dialect {
        ToolDialect::Gemma => &["<|tool_call>"],
        ToolDialect::Phi => &["<|tool_call|>"],
        ToolDialect::Llama => &["<|python_tag|>"],
        ToolDialect::JsonXml => &["<tool_call>"],
        ToolDialect::QwenXml | ToolDialect::Unknown => {
            &["<tool_call>", "<function=", "<parameter="]
        }
    };
    let mut earliest = text.len();
    for marker in markers {
        if let Some(index) = text.find(marker) {
            earliest = earliest.min(index);
        }
    }
    if earliest < text.len() {
        return earliest;
    }

    let partials: &[&str] = match dialect {
        ToolDialect::Gemma => &["<|tool_call"],
        ToolDialect::Phi => &["<|tool_call", "<|/tool_call"],
        ToolDialect::Llama => &["<|python_tag"],
        ToolDialect::JsonXml => &["<tool_call", "</tool_call"],
        ToolDialect::QwenXml | ToolDialect::Unknown => &[
            "<tool_call",
            "<function",
            "<parameter",
            "</tool_call",
            "</function",
            "</parameter",
        ],
    };
    if let Some(open) = text.rfind('<') {
        let tail = &text[open..];
        if partials.iter().any(|partial| partial.starts_with(tail)) {
            return open;
        }
    }
    text.len()
}

pub fn parse_text_tool_calls(dialect: ToolDialect, text: &str) -> TextTools {
    let result = match dialect {
        ToolDialect::Unknown => return TextTools::Absent,
        ToolDialect::QwenXml => parse_qwen_xml(text),
        ToolDialect::JsonXml => parse_wrapped_json(text, "<tool_call>", "</tool_call>"),
        ToolDialect::Phi => parse_wrapped_json(text, "<|tool_call|>", "<|/tool_call|>"),
        ToolDialect::Llama => parse_wrapped_json(text, "<|python_tag|>", ""),
        ToolDialect::Gemma => parse_gemma(text),
    };
    match result {
        Ok(None) => {
            if has_text_tool_markup(text, dialect) {
                TextTools::Rejected(reject_reason(dialect))
            } else {
                TextTools::Absent
            }
        }
        Ok(Some((content, calls))) => {
            if calls.is_empty() {
                TextTools::Rejected(reject_reason(dialect))
            } else {
                TextTools::Parsed { content, calls }
            }
        }
        Err(message) => TextTools::Rejected(message),
    }
}

fn reject_reason(dialect: ToolDialect) -> String {
    match dialect {
        ToolDialect::Gemma => {
            "The Gemma 4 tool call was incomplete or not valid Gemma DSL. No call was executed."
                .to_string()
        }
        ToolDialect::Phi => {
            "The Phi tool call was not a complete JSON list inside <|tool_call|>. No call was executed."
                .to_string()
        }
        ToolDialect::Llama => {
            "The Llama tool call was not a complete JSON object after <|python_tag|>. No call was executed."
                .to_string()
        }
        ToolDialect::JsonXml => {
            "The tool call was not a complete JSON object inside <tool_call>. No call was executed."
                .to_string()
        }
        ToolDialect::QwenXml => {
            "The Qwen XML tool call was incomplete. No call was executed.".to_string()
        }
        ToolDialect::Unknown => "No complete tool call was found.".to_string(),
    }
}

fn parse_qwen_xml(text: &str) -> Result<Option<(String, Vec<ParsedToolCall>)>, String> {
    let (content, calls) = extract_text_tool_calls(text);
    if calls.is_empty() {
        Ok(None)
    } else {
        Ok(Some((content, calls)))
    }
}

pub fn extract_text_tool_calls(text: &str) -> (String, Vec<ParsedToolCall>) {
    let mut visible = String::new();
    let mut calls = Vec::new();
    let mut rest = text;

    loop {
        while rest.starts_with("<tool_call>") {
            rest = &rest["<tool_call>".len()..];
        }

        let Some(fn_start) = rest.find("<function=") else {
            break;
        };

        visible.push_str(&rest[..fn_start]);
        rest = &rest[fn_start..];

        let block_end = rest
            .find("</function>")
            .map(|index| index + "</function>".len())
            .unwrap_or(rest.len());
        let block = &rest[..block_end];
        rest = &rest[block_end..];

        rest = rest.trim_start_matches(['\n', '\r', ' ']);
        if rest.starts_with("</tool_call>") {
            rest = &rest["</tool_call>".len()..];
        }

        if let Some(call) = parse_xml_tool_call_block(block) {
            calls.push(call);
        }
    }

    if !has_text_tool_markup(rest, ToolDialect::QwenXml) {
        visible.push_str(rest);
    }

    let visible = visible
        .replace("</tool_call>", "")
        .replace("<tool_call>", "")
        .trim_end()
        .to_string();

    (visible, calls)
}

fn find_parameter_value_end(text: &str) -> usize {
    let mut end = text.len();
    for marker in ["</parameter>", "<parameter=", "</function>", "</tool_call>"] {
        if let Some(index) = text.find(marker) {
            end = end.min(index);
        }
    }
    end
}

fn parse_xml_tool_call_block(block: &str) -> Option<ParsedToolCall> {
    let function_start = block.find("<function=")?;
    let after_name = &block[function_start + "<function=".len()..];
    let name_end = after_name.find('>')?;
    let name = after_name[..name_end].trim();
    if name.is_empty() {
        return None;
    }

    let mut params_text = &after_name[name_end + 1..];
    if let Some(end) = params_text.rfind("</function>") {
        params_text = &params_text[..end];
    }

    let mut args = serde_json::Map::new();
    let mut cursor = params_text;
    while let Some(param_start) = cursor.find("<parameter=") {
        let after_key = &cursor[param_start + "<parameter=".len()..];
        let key_end = after_key.find('>')?;
        let key = after_key[..key_end].trim();
        if key.is_empty() {
            cursor = &after_key[key_end.saturating_add(1)..];
            continue;
        }

        let value_text = &after_key[key_end + 1..];
        let value_end = find_parameter_value_end(value_text);
        let value = value_text[..value_end].trim();
        args.insert(key.to_string(), Value::String(value.to_string()));
        cursor = &value_text[value_end..];
    }

    if args.is_empty() {
        return None;
    }

    Some(ParsedToolCall {
        name: name.to_string(),
        arguments: serde_json::to_string(&Value::Object(args)).ok()?,
    })
}

/// `close` may be empty when the dialect has no closer (Llama, or a stop
/// token already consumed the closer).
fn parse_wrapped_json(
    text: &str,
    open: &str,
    close: &str,
) -> Result<Option<(String, Vec<ParsedToolCall>)>, String> {
    if !text.contains(open) {
        return Ok(None);
    }
    let mut visible = String::new();
    let mut calls = Vec::new();
    let mut rest = text;
    while let Some(start) = rest.find(open) {
        visible.push_str(&rest[..start]);
        let after = &rest[start + open.len()..];
        let trimmed = after.trim_start_matches([' ', '\n', '\r', '\t']);
        let (value, used) = take_json(trimmed)?;
        let mut next = trimmed[used..].trim_start_matches([' ', '\n', '\r', '\t']);
        if !close.is_empty()
            && let Some(stripped) = next.strip_prefix(close)
        {
            next = stripped;
        }
        calls.extend(calls_from_value(value)?);
        rest = next;
    }
    visible.push_str(rest);
    Ok(Some((visible.trim_end().to_string(), calls)))
}

fn take_json(input: &str) -> Result<(Value, usize), String> {
    // StreamDeserializer::byte_offset is the public way to slice one JSON
    // value and leave the chat-template closer that follows it.
    let mut stream = serde_json::Deserializer::from_str(input).into_iter::<Value>();
    let value = match stream.next() {
        Some(Ok(value)) => value,
        Some(Err(error)) => return Err(format!("tool call JSON is incomplete: {error}")),
        None => return Err("tool call JSON is incomplete".to_string()),
    };
    Ok((value, stream.byte_offset()))
}

fn calls_from_value(value: Value) -> Result<Vec<ParsedToolCall>, String> {
    match value {
        Value::Array(items) => {
            if items.is_empty() {
                return Err("tool call list was empty".to_string());
            }
            items.into_iter().map(call_from_object).collect()
        }
        other => Ok(vec![call_from_object(other)?]),
    }
}

fn call_from_object(value: Value) -> Result<ParsedToolCall, String> {
    let mut obj = match value {
        Value::Object(map) => map,
        _ => return Err("tool call is not a JSON object".to_string()),
    };
    if let Some(Value::Object(function)) = obj.remove("function") {
        obj = function;
    }
    let name = obj
        .get("name")
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_string();
    if name.is_empty() {
        return Err("tool call is missing a name".to_string());
    }
    let args = obj
        .remove("arguments")
        .or_else(|| obj.remove("parameters"))
        .unwrap_or_else(|| Value::Object(Map::new()));
    let arguments = match args {
        Value::String(text) => match serde_json::from_str::<Value>(&text) {
            Ok(Value::Object(_)) => text,
            _ => serde_json::to_string(&Value::String(text)).map_err(|error| error.to_string())?,
        },
        other => serde_json::to_string(&other).map_err(|error| error.to_string())?,
    };
    Ok(ParsedToolCall { name, arguments })
}

fn parse_gemma(text: &str) -> Result<Option<(String, Vec<ParsedToolCall>)>, String> {
    const OPEN: &str = "<|tool_call>";
    const CLOSE: &str = "<tool_call|>";
    if !text.contains(OPEN) {
        return Ok(None);
    }
    let mut visible = String::new();
    let mut calls = Vec::new();
    let mut rest = text;
    while let Some(start) = rest.find(OPEN) {
        visible.push_str(&rest[..start]);
        let after = &rest[start + OPEN.len()..];
        let (block, consumed_close) = if let Some(end) = after.find(CLOSE) {
            (&after[..end], true)
        } else {
            (after, false)
        };
        let (name, args, consumed) = parse_gemma_call(block)?;
        calls.push(ParsedToolCall {
            name,
            arguments: serde_json::to_string(&args).map_err(|error| error.to_string())?,
        });
        if consumed_close {
            if !block[consumed..].trim().is_empty() {
                return Err(
                    "Gemma tool call has trailing text before its closer. No call was executed."
                        .to_string(),
                );
            }
            rest = &after[block.len() + CLOSE.len()..];
        } else {
            rest = &block[consumed..];
        }
    }
    Ok(Some((visible.trim_end().to_string(), calls)))
}

fn parse_gemma_call(block: &str) -> Result<(String, Value, usize), String> {
    let trimmed = block.trim_start();
    let lead = block.len() - trimmed.len();
    let Some(body) = trimmed.strip_prefix("call:") else {
        return Err(
            "Gemma tool call is missing the call: prefix. No call was executed.".to_string(),
        );
    };
    let before_body = lead + (trimmed.len() - body.len());
    let body_trimmed = body.trim_start();
    let body_lead = body.len() - body_trimmed.len();
    let Some(brace) = body_trimmed.find('{') else {
        return Err(
            "Gemma tool call is missing its argument object. No call was executed.".to_string(),
        );
    };
    let name = body_trimmed[..brace].trim();
    if name.is_empty()
        || !name
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || ch == '_' || ch == '-')
    {
        return Err(
            "Gemma tool call name is empty or not a plain identifier. No call was executed."
                .to_string(),
        );
    }
    let arg_input = &body_trimmed[brace..];
    let mut parser = GemmaParser::new(arg_input);
    let args = parser.parse_value().map_err(|error| {
        format!("Gemma tool call could not be parsed ({error}). No call was executed.")
    })?;
    if !args.is_object() {
        return Err(
            "Gemma tool call arguments are not an object. No call was executed.".to_string(),
        );
    }
    let consumed = before_body + body_lead + brace + parser.pos;
    Ok((name.to_string(), args, consumed))
}

struct GemmaParser<'a> {
    source: &'a str,
    pos: usize,
}

impl<'a> GemmaParser<'a> {
    fn new(source: &'a str) -> Self {
        Self { source, pos: 0 }
    }

    fn remainder(&self) -> &'a str {
        &self.source[self.pos..]
    }

    fn skip_ws(&mut self) {
        while let Some(ch) = self.remainder().chars().next() {
            if ch.is_whitespace() {
                self.pos += ch.len_utf8();
            } else {
                break;
            }
        }
    }

    fn parse_value(&mut self) -> Result<Value, String> {
        self.skip_ws();
        let rest = self.remainder();
        if rest.starts_with("<|\"|>") {
            return self.parse_gemma_string().map(Value::String);
        }
        if rest.starts_with('"') {
            return self.parse_json_string().map(Value::String);
        }
        if rest.starts_with('{') {
            return self.parse_object();
        }
        if rest.starts_with('[') {
            return self.parse_array();
        }
        if rest.starts_with("true") {
            self.pos += 4;
            return Ok(Value::Bool(true));
        }
        if rest.starts_with("false") {
            self.pos += 5;
            return Ok(Value::Bool(false));
        }
        if rest.starts_with("null") {
            self.pos += 4;
            return Ok(Value::Null);
        }
        self.parse_number()
    }

    fn parse_gemma_string(&mut self) -> Result<String, String> {
        const DELIM: &str = "<|\"|>";
        if !self.remainder().starts_with(DELIM) {
            return Err("expected <|\"|>".to_string());
        }
        self.pos += DELIM.len();
        let Some(end) = self.remainder().find(DELIM) else {
            return Err("unterminated <|\"|> string".to_string());
        };
        let content = self.remainder()[..end].to_string();
        self.pos += end + DELIM.len();
        Ok(content)
    }

    fn parse_json_string(&mut self) -> Result<String, String> {
        let bytes = self.remainder().as_bytes();
        if bytes.first() != Some(&b'"') {
            return Err("expected '\"'".to_string());
        }
        let mut index = 1;
        let mut escaped = false;
        while index < bytes.len() {
            if escaped {
                escaped = false;
            } else if bytes[index] == b'\\' {
                escaped = true;
            } else if bytes[index] == b'"' {
                let slice = &self.remainder()[..=index];
                let parsed: String = serde_json::from_str(slice)
                    .map_err(|error| format!("invalid JSON string: {error}"))?;
                self.pos += index + 1;
                return Ok(parsed);
            }
            index += 1;
        }
        Err("unterminated JSON string".to_string())
    }

    fn parse_object(&mut self) -> Result<Value, String> {
        if !self.remainder().starts_with('{') {
            return Err("expected '{'".to_string());
        }
        self.pos += 1;
        let mut map = Map::new();
        self.skip_ws();
        if self.remainder().starts_with('}') {
            self.pos += 1;
            return Ok(Value::Object(map));
        }
        loop {
            self.skip_ws();
            let key = if self.remainder().starts_with("<|\"|>") {
                self.parse_gemma_string()?
            } else if self.remainder().starts_with('"') {
                self.parse_json_string()?
            } else {
                self.parse_ident()?
            };
            self.skip_ws();
            if !self.remainder().starts_with(':') {
                return Err(format!("expected ':' after key '{key}'"));
            }
            self.pos += 1;
            let value = self.parse_value()?;
            map.insert(key, value);
            self.skip_ws();
            if self.remainder().starts_with(',') {
                self.pos += 1;
                continue;
            } else if self.remainder().starts_with('}') {
                self.pos += 1;
                break;
            } else {
                return Err(format!("expected ',' or '}}' near {}", self.remainder()));
            }
        }
        Ok(Value::Object(map))
    }

    fn parse_array(&mut self) -> Result<Value, String> {
        if !self.remainder().starts_with('[') {
            return Err("expected '['".to_string());
        }
        self.pos += 1;
        let mut items = Vec::new();
        self.skip_ws();
        if self.remainder().starts_with(']') {
            self.pos += 1;
            return Ok(Value::Array(items));
        }
        loop {
            items.push(self.parse_value()?);
            self.skip_ws();
            if self.remainder().starts_with(',') {
                self.pos += 1;
                continue;
            } else if self.remainder().starts_with(']') {
                self.pos += 1;
                break;
            } else {
                return Err(format!("expected ',' or ']' near {}", self.remainder()));
            }
        }
        Ok(Value::Array(items))
    }

    fn parse_ident(&mut self) -> Result<String, String> {
        let start = self.pos;
        while let Some(ch) = self.remainder().chars().next() {
            if ch.is_ascii_alphanumeric() || ch == '_' || ch == '-' {
                self.pos += ch.len_utf8();
            } else {
                break;
            }
        }
        if self.pos == start {
            return Err(format!("expected identifier near {}", self.remainder()));
        }
        Ok(self.source[start..self.pos].to_string())
    }

    fn parse_number(&mut self) -> Result<Value, String> {
        let start = self.pos;
        while let Some(ch) = self.remainder().chars().next() {
            if ch.is_ascii_digit() || matches!(ch, '-' | '+' | '.' | 'e' | 'E') {
                self.pos += ch.len_utf8();
            } else {
                break;
            }
        }
        let token = &self.source[start..self.pos];
        if token.is_empty() {
            return Err(format!("unexpected token near {}", self.remainder()));
        }
        if let Ok(integer) = token.parse::<i64>() {
            Ok(Value::Number(integer.into()))
        } else if let Ok(float) = token.parse::<f64>() {
            serde_json::Number::from_f64(float)
                .map(Value::Number)
                .ok_or_else(|| format!("non-finite number {token}"))
        } else {
            Err(format!("invalid number {token}"))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_each_cognicore_family_and_ignores_the_others() {
        assert_eq!(
            detect("<tool_call><function=read_file></function></tool_call>"),
            ToolDialect::QwenXml
        );
        assert_eq!(
            detect("<tool_call>\n{\"name\": \"fn\", \"arguments\": {}}\n</tool_call>"),
            ToolDialect::JsonXml
        );
        assert_eq!(
            detect("<|tool_call|>[{\"name\":\"fn\"}]<|/tool_call|>"),
            ToolDialect::Phi
        );
        assert_eq!(
            detect("<|python_tag|>{\"name\": \"fn\", \"parameters\": {}}"),
            ToolDialect::Llama
        );
        assert_eq!(
            detect("<|tool_call>call:name{}<tool_call|>"),
            ToolDialect::Gemma
        );
        assert_eq!(detect("plain chat"), ToolDialect::Unknown);
        assert_eq!(from_hint("falcon"), ToolDialect::JsonXml);
        assert_eq!(from_hint("gemma"), ToolDialect::Gemma);
    }

    #[test]
    fn parses_qwen_xml_and_leaves_the_prose() {
        let text = "I'll write it.\n<tool_call>\n<function=create_file>\n<parameter=file_path>\nhello.py\n</parameter>\n<parameter=content>\nprint(1)\n</parameter>\n</function>\n</tool_call>";
        let TextTools::Parsed { content, calls } =
            parse_text_tool_calls(ToolDialect::QwenXml, text)
        else {
            panic!("expected a call");
        };
        assert!(content.contains("write it"));
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].name, "create_file");
        let args: Value = serde_json::from_str(&calls[0].arguments).unwrap();
        assert_eq!(args["file_path"], "hello.py");
    }

    #[test]
    fn parses_json_xml_phi_and_llama_including_parameter_names() {
        let lucy = "<tool_call>\n{\"name\":\"create_file\",\"arguments\":{\"file_path\":\"a.py\",\"content\":\"x\"}}\n</tool_call>";
        let TextTools::Parsed { calls, .. } = parse_text_tool_calls(ToolDialect::JsonXml, lucy)
        else {
            panic!("lucy");
        };
        assert_eq!(calls[0].name, "create_file");

        let string_args = "<tool_call>{\"name\":\"create_file\",\"arguments\":\"{\\\"file_path\\\":\\\"a.py\\\"}\"}</tool_call>";
        let TextTools::Parsed { calls, .. } =
            parse_text_tool_calls(ToolDialect::JsonXml, string_args)
        else {
            panic!("string args");
        };
        let args: Value = serde_json::from_str(&calls[0].arguments).unwrap();
        assert_eq!(args["file_path"], "a.py");

        let phi = "<|tool_call|>[{\"name\":\"read_file\",\"arguments\":{\"file_path\":\"a.py\"}}]<|/tool_call|>";
        let TextTools::Parsed { calls, .. } = parse_text_tool_calls(ToolDialect::Phi, phi) else {
            panic!("phi");
        };
        assert_eq!(calls[0].name, "read_file");

        let llama =
            "Sure.\n<|python_tag|>{\"name\":\"read_file\",\"parameters\":{\"file_path\":\"a.py\"}}";
        let TextTools::Parsed { content, calls } = parse_text_tool_calls(ToolDialect::Llama, llama)
        else {
            panic!("llama");
        };
        assert!(content.contains("Sure"));
        let args: Value = serde_json::from_str(&calls[0].arguments).unwrap();
        assert_eq!(args["file_path"], "a.py");
    }

    #[test]
    fn parses_gemma_with_and_without_the_closer_and_rejects_a_broken_string() {
        let text = "<|tool_call>call:create_file{content:<|\"|>print(1)<|\"|>,file_path:<|\"|>hello.py<|\"|>}<tool_call|>";
        let TextTools::Parsed { calls, .. } = parse_text_tool_calls(ToolDialect::Gemma, text)
        else {
            panic!("gemma");
        };
        let args: Value = serde_json::from_str(&calls[0].arguments).unwrap();
        assert_eq!(args["file_path"], "hello.py");
        assert_eq!(args["content"], "print(1)");

        let hyphen = "<|tool_call>call:web-search{query:<|\"|>rust<|\"|>}<tool_call|>";
        let TextTools::Parsed { calls, .. } = parse_text_tool_calls(ToolDialect::Gemma, hyphen)
        else {
            panic!("hyphenated gemma name");
        };
        assert_eq!(calls[0].name, "web-search");

        let stopped = "<|tool_call>call:read_file{file_path:<|\"|>hello.py<|\"|>}";
        let TextTools::Parsed { calls, .. } = parse_text_tool_calls(ToolDialect::Gemma, stopped)
        else {
            panic!("stopped gemma");
        };
        assert_eq!(calls[0].name, "read_file");

        let broken = "<|tool_call>call:create_file{file_path:<|\"|>oops<tool_call|>";
        assert!(matches!(
            parse_text_tool_calls(ToolDialect::Gemma, broken),
            TextTools::Rejected(_)
        ));
        assert!(matches!(
            parse_text_tool_calls(
                ToolDialect::QwenXml,
                "<|tool_call>call:read_file{}<tool_call|>"
            ),
            TextTools::Absent
        ));
    }

    #[test]
    fn stop_sequences_match_the_family_closer() {
        assert_eq!(stop_sequence(ToolDialect::QwenXml), Some("</tool_call>"));
        assert_eq!(stop_sequence(ToolDialect::JsonXml), Some("</tool_call>"));
        assert_eq!(stop_sequence(ToolDialect::Phi), Some("<|/tool_call|>"));
        assert_eq!(stop_sequence(ToolDialect::Gemma), Some("<tool_call|>"));
        assert_eq!(stop_sequence(ToolDialect::Llama), None);
    }
}
