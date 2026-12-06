import Foundation

enum TJSValue: Codable, Equatable {
    case number(Double)
    case string(String)
    case bool(Bool)
    case void

    var asDouble: Double {
        switch self {
        case .number(let n): return n
        case .bool(let b): return b ? 1 : 0
        case .string(let s): return Double(s) ?? 0
        case .void: return 0
        }
    }

    var asBool: Bool {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return !s.isEmpty && s != "0" && s.lowercased() != "false"
        case .void: return false
        }
    }

    var asString: String {
        switch self {
        case .string(let s): return s
        case .number(let n):
            if n.rounded() == n { return String(Int(n)) }
            return String(n)
        case .bool(let b): return b ? "true" : "false"
        case .void: return ""
        }
    }
}

/// Lightweight TJS2 expression evaluator for KAG3 `[eval]`, `[if]`, `[emb]`, and `[iscript]` blocks.
final class TJSEvaluator {
    var vars: [String: TJSValue] = [:]

    func executeBlock(_ script: String, macroParams: [String: String] = [:]) {
        let lines = script
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: CharacterSet(charactersIn: "\n;"))
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("//") { continue }
            _ = evaluate(trimmed, macroParams: macroParams)
        }
    }

    @discardableResult
    func evaluate(_ expression: String, macroParams: [String: String] = [:]) -> TJSValue {
        let expr = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if expr.isEmpty { return .void }

        // Handle postfix ++ / --
        if expr.hasSuffix("++") {
            let key = String(expr.dropLast(2)).trimmingCharacters(in: .whitespaces)
            let next = (lookup(key, macroParams: macroParams).asDouble) + 1
            vars[key] = .number(next)
            return .number(next)
        }
        if expr.hasSuffix("--") {
            let key = String(expr.dropLast(2)).trimmingCharacters(in: .whitespaces)
            let next = (lookup(key, macroParams: macroParams).asDouble) - 1
            vars[key] = .number(next)
            return .number(next)
        }

        // Handle compound assignments (+=, -=, *=, /=) and simple assignment (=)
        for op in ["+=", "-=", "*=", "/="] {
            if let idx = findTopLevelOperator(expr, op: op) {
                let lhs = String(expr[..<idx]).trimmingCharacters(in: .whitespaces)
                let rhs = String(expr[expr.index(idx, offsetBy: op.count)...])
                let cur = lookup(lhs, macroParams: macroParams)
                let rv = evaluate(rhs, macroParams: macroParams)
                let updated: TJSValue
                switch op {
                case "+=":
                    if case .string = cur {
                        updated = .string(cur.asString + rv.asString)
                    } else if case .string = rv {
                        updated = .string(cur.asString + rv.asString)
                    } else {
                        updated = .number(cur.asDouble + rv.asDouble)
                    }
                case "-=": updated = .number(cur.asDouble - rv.asDouble)
                case "*=": updated = .number(cur.asDouble * rv.asDouble)
                case "/=": updated = .number(rv.asDouble == 0 ? 0 : cur.asDouble / rv.asDouble)
                default: updated = rv
                }
                vars[lhs] = updated
                return updated
            }
        }

        if let idx = findTopLevelSingleEquals(expr) {
            var lhs = String(expr[..<idx]).trimmingCharacters(in: .whitespaces)
            if lhs.hasPrefix("var ") { lhs = String(lhs.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
            let rhs = String(expr[expr.index(after: idx)...])
            let val = evaluate(rhs, macroParams: macroParams)
            vars[lhs] = val
            return val
        }

        return evalExpression(expr, macroParams: macroParams)
    }

    private func evalExpression(_ raw: String, macroParams: [String: String]) -> TJSValue {
        var expr = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while expr.hasPrefix("(") && expr.hasSuffix(")") && isFullyWrappedInParens(expr) {
            expr = String(expr.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if expr.isEmpty { return .void }

        // Ternary cond ? a : b
        if let qIdx = findTopLevelOperator(expr, op: "?"),
           let cIdx = findTopLevelOperator(String(expr[expr.index(after: qIdx)...]), op: ":") {
            let condStr = String(expr[..<qIdx])
            let afterQ = String(expr[expr.index(after: qIdx)...])
            let trueStr = String(afterQ[..<cIdx])
            let falseStr = String(afterQ[afterQ.index(after: cIdx)...])
            return evalExpression(condStr, macroParams: macroParams).asBool
                ? evalExpression(trueStr, macroParams: macroParams)
                : evalExpression(falseStr, macroParams: macroParams)
        }

        // Logical OR
        if let idx = findTopLevelOperator(expr, op: "||") {
            let l = evalExpression(String(expr[..<idx]), macroParams: macroParams)
            if l.asBool { return .bool(true) }
            return .bool(evalExpression(String(expr[expr.index(idx, offsetBy: 2)...]), macroParams: macroParams).asBool)
        }

        // Logical AND
        if let idx = findTopLevelOperator(expr, op: "&&") {
            let l = evalExpression(String(expr[..<idx]), macroParams: macroParams)
            if !l.asBool { return .bool(false) }
            return .bool(evalExpression(String(expr[expr.index(idx, offsetBy: 2)...]), macroParams: macroParams).asBool)
        }

        // Equality & Comparison
        for op in ["===", "!==", "==", "!=", "<=", ">=", "<", ">"] {
            if let idx = findTopLevelOperator(expr, op: op) {
                let l = evalExpression(String(expr[..<idx]), macroParams: macroParams)
                let r = evalExpression(String(expr[expr.index(idx, offsetBy: op.count)...]), macroParams: macroParams)
                let res: Bool
                switch op {
                case "==", "===":
                    if case .string = l { res = l.asString == r.asString }
                    else if case .string = r { res = l.asString == r.asString }
                    else { res = l.asDouble == r.asDouble }
                case "!=", "!==":
                    if case .string = l { res = l.asString != r.asString }
                    else if case .string = r { res = l.asString != r.asString }
                    else { res = l.asDouble != r.asDouble }
                case "<": res = l.asDouble < r.asDouble
                case ">": res = l.asDouble > r.asDouble
                case "<=": res = l.asDouble <= r.asDouble
                case ">=": res = l.asDouble >= r.asDouble
                default: res = false
                }
                return .bool(res)
            }
        }

        // Additive (+, -)
        if let (idx, op) = findLastTopLevelBinary(expr, ops: ["+", "-"]) {
            let l = evalExpression(String(expr[..<idx]), macroParams: macroParams)
            let r = evalExpression(String(expr[expr.index(after: idx)...]), macroParams: macroParams)
            if op == "+" {
                if case .string = l { return .string(l.asString + r.asString) }
                if case .string = r { return .string(l.asString + r.asString) }
                return .number(l.asDouble + r.asDouble)
            } else {
                return .number(l.asDouble - r.asDouble)
            }
        }

        // Multiplicative (*, /, %)
        if let (idx, op) = findLastTopLevelBinary(expr, ops: ["*", "/", "%"]) {
            let l = evalExpression(String(expr[..<idx]), macroParams: macroParams)
            let r = evalExpression(String(expr[expr.index(after: idx)...]), macroParams: macroParams)
            switch op {
            case "*": return .number(l.asDouble * r.asDouble)
            case "/": return .number(r.asDouble == 0 ? 0 : l.asDouble / r.asDouble)
            case "%": return .number(r.asDouble == 0 ? 0 : Double(Int(l.asDouble) % Int(r.asDouble)))
            default: break
            }
        }

        // Unary ! and -
        if expr.hasPrefix("!") {
            return .bool(!evalExpression(String(expr.dropFirst()), macroParams: macroParams).asBool)
        }
        if expr.hasPrefix("-") {
            return .number(-evalExpression(String(expr.dropFirst()), macroParams: macroParams).asDouble)
        }

        // Literals
        if (expr.hasPrefix("\"") && expr.hasSuffix("\"")) || (expr.hasPrefix("'") && expr.hasSuffix("'")) {
            if expr.count >= 2 {
                return .string(String(expr.dropFirst().dropLast()))
            }
            return .string("")
        }
        if expr == "true" { return .bool(true) }
        if expr == "false" { return .bool(false) }
        if expr == "void" || expr == "null" { return .void }
        if let num = Double(expr) { return .number(num) }

        // Common built-in functions
        if expr == "Math.random()" {
            return .number(Double.random(in: 0..<1))
        }
        if expr.hasPrefix("int(") && expr.hasSuffix(")") {
            let inner = String(expr.dropFirst(4).dropLast())
            return .number(Double(Int(evalExpression(inner, macroParams: macroParams).asDouble)))
        }
        if expr.hasPrefix("Math.floor(") && expr.hasSuffix(")") {
            let inner = String(expr.dropFirst(11).dropLast())
            return .number(floor(evalExpression(inner, macroParams: macroParams).asDouble))
        }

        return lookup(expr, macroParams: macroParams)
    }

    private func lookup(_ key: String, macroParams: [String: String]) -> TJSValue {
        if key.hasPrefix("mp.") {
            let paramName = String(key.dropFirst(3))
            if let raw = macroParams[paramName] {
                if let n = Double(raw) { return .number(n) }
                return .string(raw)
            }
            return .void
        }
        return vars[key] ?? .number(0)
    }

    private func isFullyWrappedInParens(_ s: String) -> Bool {
        var depth = 0
        var inQuote: Character?
        for (i, ch) in s.enumerated() {
            if let q = inQuote {
                if ch == q { inQuote = nil }
                continue
            }
            if ch == "\"" || ch == "'" { inQuote = ch; continue }
            if ch == "(" { depth += 1 }
            else if ch == ")" {
                depth -= 1
                if depth == 0 && i < s.count - 1 { return false }
            }
        }
        return depth == 0
    }

    private func findTopLevelOperator(_ s: String, op: String) -> String.Index? {
        var depth = 0
        var inQuote: Character?
        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            if let q = inQuote {
                if ch == q { inQuote = nil }
                idx = s.index(after: idx)
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
                idx = s.index(after: idx)
                continue
            }
            if ch == "(" || ch == "[" { depth += 1 }
            else if ch == ")" || ch == "]" { depth = max(0, depth - 1) }
            else if depth == 0 && s[idx...].hasPrefix(op) {
                // Guard `<` not matching `<=`, `=` not matching `==`
                if (op == "<" || op == ">") && s[idx...].hasPrefix(op + "=") {
                    idx = s.index(idx, offsetBy: 2)
                    continue
                }
                return idx
            }
            idx = s.index(after: idx)
        }
        return nil
    }

    private func findTopLevelSingleEquals(_ s: String) -> String.Index? {
        var depth = 0
        var inQuote: Character?
        var idx = s.startIndex
        var prev: Character = " "
        while idx < s.endIndex {
            let ch = s[idx]
            if let q = inQuote {
                if ch == q { inQuote = nil }
                prev = ch
                idx = s.index(after: idx)
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
                prev = ch
                idx = s.index(after: idx)
                continue
            }
            if ch == "(" || ch == "[" { depth += 1 }
            else if ch == ")" || ch == "]" { depth = max(0, depth - 1) }
            else if depth == 0 && ch == "=" {
                let nextIdx = s.index(after: idx)
                let nextChar: Character = nextIdx < s.endIndex ? s[nextIdx] : " "
                if prev != "=" && prev != "!" && prev != "<" && prev != ">" && prev != "+" && prev != "-" && prev != "*" && prev != "/" && nextChar != "=" {
                    return idx
                }
            }
            prev = ch
            idx = s.index(after: idx)
        }
        return nil
    }

    private func findLastTopLevelBinary(_ s: String, ops: [Character]) -> (String.Index, Character)? {
        var depth = 0
        var inQuote: Character?
        var found: (String.Index, Character)?
        var idx = s.startIndex
        var prevNonSpace: Character?

        while idx < s.endIndex {
            let ch = s[idx]
            if let q = inQuote {
                if ch == q { inQuote = nil }
                idx = s.index(after: idx)
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
                prevNonSpace = ch
                idx = s.index(after: idx)
                continue
            }
            if ch == "(" || ch == "[" { depth += 1 }
            else if ch == ")" || ch == "]" { depth = max(0, depth - 1) }
            else if depth == 0 && ops.contains(ch) {
                // Skip unary +/- right after operator or at start
                if let p = prevNonSpace, !["+", "-", "*", "/", "(", "=", "!", "<", ">", "&", "|", "?"].contains(p) {
                    found = (idx, ch)
                }
            }
            if !ch.isWhitespace { prevNonSpace = ch }
            idx = s.index(after: idx)
        }
        return found
    }
}
