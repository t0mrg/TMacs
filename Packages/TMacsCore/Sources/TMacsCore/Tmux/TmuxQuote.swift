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
