import Foundation

/// Turns leftover LaTeX into plain readable text, so a saved draft is legible in any editor,
/// not only in the app's Markdown view.
enum LatexText {
    static func readable(_ source: String) -> String {
        var text = source
        text = expandRepeatedly(text, "\\frac", 2) { "(\($0[0]))/(\($0[1]))" }
        text = expandRepeatedly(text, "\\dfrac", 2) { "(\($0[0]))/(\($0[1]))" }
        text = expandRepeatedly(text, "\\tfrac", 2) { "(\($0[0]))/(\($0[1]))" }
        text = expandRepeatedly(text, "\\sqrt", 1) { "√(\($0[0]))" }
        for wrapper in ["\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\operatorname", "\\mbox"] {
            text = expandRepeatedly(text, wrapper, 1) { $0[0] }
        }
        for symbol in symbols {
            text = text.replacingOccurrences(of: symbol.key, with: symbol.value)
        }
        text = scripts(text)
        for delimiter in ["\\[", "\\]", "\\(", "\\)", "$$"] {
            text = text.replacingOccurrences(of: delimiter, with: "")
        }
        text = text.replacingOccurrences(of: "\\\\", with: "\n")
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        return text
    }

    private static let symbols: [String: String] = [
        "\\cdot": "·", "\\times": "×", "\\div": "÷", "\\pm": "±", "\\mp": "∓",
        "\\le": "≤", "\\leq": "≤", "\\ge": "≥", "\\geq": "≥", "\\neq": "≠", "\\approx": "≈",
        "\\infty": "∞", "\\sum": "∑", "\\int": "∫", "\\partial": "∂", "\\Delta": "Δ", "\\delta": "δ",
        "\\alpha": "α", "\\beta": "β", "\\gamma": "γ", "\\theta": "θ", "\\lambda": "λ", "\\mu": "μ",
        "\\pi": "π", "\\rho": "ρ", "\\sigma": "σ", "\\tau": "τ", "\\phi": "φ", "\\omega": "ω",
        "\\Omega": "Ω", "\\rightarrow": "→", "\\to": "→", "\\Rightarrow": "⇒", "\\degree": "°",
        "\\left": "", "\\right": "", "\\displaystyle": "", "\\!": "", "\\;": " ", "\\,": " ", ":": " ",
        "\\circ": "°", "\\sin": "sin ", "\\cos": "cos ", "\\tan": "tan ", "\\log": "log ",
        "\\ln": "ln ", "\\max": "max ", "\\min": "min ", "\\lim": "lim ",
        "\\quad": "   ", "\\qquad": "     ",
    ]

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷",
        "8": "⁸", "9": "⁹", "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ",
    ]
    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇",
        "8": "₈", "9": "₉", "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎", "n": "ₙ", "i": "ᵢ",
    ]

    private static func scripts(_ text: String) -> String {
        var characters = Array(text)
        var result = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            guard (character == "^" || character == "_"), index + 1 < characters.count else {
                result.append(character); index += 1; continue
            }
            var body = ""
            var cursor = index + 1
            if characters[cursor] == "{" {
                var depth = 0
                while cursor < characters.count {
                    if characters[cursor] == "{" { depth += 1 }
                    if characters[cursor] == "}" { depth -= 1; if depth == 0 { break } }
                    cursor += 1
                }
                guard cursor < characters.count else { result.append(character); index += 1; continue }
                body = String(characters[(index + 2)..<cursor])
                cursor += 1
            } else {
                body = String(characters[cursor]); cursor += 1
            }
            if body == "°" {
                result += "°"; index = cursor; continue
            }
            let map = character == "^" ? superscripts : subscripts
            if body.allSatisfy({ map[$0] != nil }) {
                result += String(body.map { map[$0]! })
            } else {
                result += (character == "^" ? "^(" : "_(") + body + ")"
            }
            index = cursor
        }
        _ = characters
        characters = []
        return result
    }

    /// Replaces `\command{..}{..}` while parsing nested braces, repeating until nothing changes.
    private static func expandRepeatedly(_ text: String, _ command: String, _ arity: Int,
                                         _ build: ([String]) -> String) -> String {
        var current = text
        for _ in 0..<20 {
            let next = expand(current, command, arity, build)
            if next == current { break }
            current = next
        }
        return current
    }

    private static func expand(_ text: String, _ command: String, _ arity: Int,
                               _ build: ([String]) -> String) -> String {
        let characters = Array(text)
        var result = ""
        var index = 0
        while index < characters.count {
            if characters[index] == "\\" {
                let end = min(index + command.count, characters.count)
                if String(characters[index..<end]) == command {
                    var cursor = end
                    var arguments: [String] = []
                    var complete = true
                    for _ in 0..<arity {
                        if let group = group(characters, &cursor) {
                            arguments.append(group)
                        } else if command == "\\frac", cursor < characters.count,
                                  characters[cursor].isLetter || characters[cursor].isNumber {
                            arguments.append(String(characters[cursor]))
                            cursor += 1
                        } else {
                            complete = false
                            break
                        }
                    }
                    if complete {
                        result += build(arguments)
                        index = cursor
                        continue
                    }
                }
            }
            result.append(characters[index])
            index += 1
        }
        return result
    }

    private static func group(_ characters: [Character], _ cursor: inout Int) -> String? {
        guard cursor < characters.count, characters[cursor] == "{" else { return nil }
        var depth = 0
        var index = cursor
        while index < characters.count {
            if characters[index] == "{" { depth += 1 }
            if characters[index] == "}" {
                depth -= 1
                if depth == 0 {
                    let body = String(characters[(cursor + 1)..<index])
                    cursor = index + 1
                    return body
                }
            }
            index += 1
        }
        return nil
    }
}
