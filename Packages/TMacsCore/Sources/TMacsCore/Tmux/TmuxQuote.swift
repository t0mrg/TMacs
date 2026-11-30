/// Quoting for arguments in tmux's own command language (not the shell's).
public enum TmuxQuote {
    /// Returns `text` as a double-quoted tmux argument. Inside double quotes tmux processes backslash
    /// escapes and `$VAR` expansion, and format-expands `#`, so those are escaped.
    /// Newlines are not representable on a single command line and become spaces.
    public static func argument(_ text: String) -> String {
        var out = "\""
        for ch in text {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "$": out += "\\$"
            case "#": out += "##"
            case "\n", "\r": out += " "
            default: out.append(ch)
            }
        }
        return out + "\""
    }

    /// Like `argument`, for commands that do not format-expand their arguments (`send-keys -l`): `#` stays as is.
    public static func literal(_ text: String) -> String {
        var out = "\""
        for ch in text {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "$": out += "\\$"
            case "\n", "\r": out += " "
            default: out.append(ch)
            }
        }
        return out + "\""
    }
}

/// Splits a tmux command line into words, honouring single quotes, double quotes and backslashes.
public enum TmuxWords {
    public static func split(_ line: String) -> [String] {
        var words: [String] = []
        var cur = "", has = false
        var quote: Character?
        var escaped = false
        for ch in line {
            if escaped { cur.append(ch); escaped = false; continue }
            if let q = quote {
                if ch == q { quote = nil } else if ch == "\\" && q == "\"" { escaped = true } else { cur.append(ch) }
            } else if ch == "'" || ch == "\"" { quote = ch; has = true }
            else if ch == "\\" { escaped = true; has = true }
            else if ch == " " { if has || !cur.isEmpty { words.append(cur); cur = ""; has = false } }
            else { cur.append(ch); has = true }
        }
        if has || !cur.isEmpty { words.append(cur) }
        return words
    }
}
