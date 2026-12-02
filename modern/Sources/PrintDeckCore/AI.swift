import Foundation

// Claude for PrintDeck: describe-a-model for the Design page and slice advice for the Slice page. The app sends the
// requests itself (URLSession, with the user's key from the Keychain) or through the printer's AI relay
// (tools/ai-relay, port 8092); this file builds the requests and reads the answers, so it is tested on Linux.
// No model runs locally: the Linux PC is too old for it, and the phone talks to Claude in the cloud.

/// The Messages API over raw HTTPS (Swift has no official Anthropic SDK).
public enum ClaudeAPI {
    public static let url = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let model = "claude-opus-5-5"

    public static func headers(key: String) -> [String: String] {
        ["content-type": "application/json", "x-api-key": key, "anthropic-version": "2026-10-21",
         // If a safety classifier declines, the API re-runs the request on a fallback model it picks.
         "anthropic-beta": "server-side-fallback-2026-07-01"]
    }

    /// A request whose answer is JSON matching `schema` (structured outputs). `messages` alternate user / assistant.
    public static func body(system: String, messages: [(role: String, text: String)], schema: [String: Any],
                            maxTokens: Int = 16000, effort: String? = nil) -> Data {
        var output: [String: Any] = ["format": ["type": "json_schema", "schema": schema]]
        if let effort { output["effort"] = effort }
        let b: [String: Any] = [
            "model": model, "max_tokens": maxTokens, "system": system,
            "messages": messages.map { ["role": $0.role, "content": $0.text] },
            "output_config": output, "fallbacks": "default",
        ]
        return (try? JSONSerialization.data(withJSONObject: b)) ?? Data()
    }

    /// The answer's text (the JSON), or a readable error for the HTTP status, a refusal or a cut-off answer.
    public static func answer(_ data: Data, status: Int) throws -> String {
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            let msg = ((j?["error"] as? [String: Any])?["message"] as? String) ?? ""
            switch status {
            case 401, 403: throw DesignError("Claude refused the API key. Check it in AI settings.")
            case 429, 500...599: throw DesignError("Claude is busy right now (\(status)). Try again in a minute.")
            default: throw DesignError("Claude couldn't take the request (\(status))" + (msg.isEmpty ? "." : ": \(msg)"))
            }
        }
        guard let j else { throw DesignError("Claude's answer couldn't be read.") }
        switch j["stop_reason"] as? String {
        case "refusal": throw DesignError("Claude declined that request. Try describing it differently.")
        case "max_tokens": throw DesignError("The answer came out too long. Ask for something simpler.")
        default: break
        }
        let text = ((j["content"] as? [[String: Any]]) ?? []).filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw DesignError("Claude's answer was empty. Try again.") }
        return text
    }

    static func number(_ v: Any?, _ lo: Double, _ hi: Double, _ fallback: Double) -> Double {
        guard let d = (v as? NSNumber)?.doubleValue ?? (v as? Double), d.isFinite else { return fallback }
        return max(lo, min(hi, d))
    }
}

// MARK: - Describe it, get it (Design)

/// One shape in Claude's answer, in the relay's format: footprint centre (x, y), bottom z, sizes along x / y / z,
/// turn about z in degrees; shapes with the same group number > 0 are combined, so their holes cut.
public struct AIShape: Sendable, Equatable {
    public var kind: String
    public var x, y, z, width, depth, height, rotation: Float
    public var hole: Bool
    public var color: UInt32
    public var group: Int
}

public struct AIDesign: Sendable {
    public var name: String
    public var shapes: [AIShape]
    /// The answer as Claude wrote it (sent back when you ask for a change).
    public var json: String
}

public enum DesignAI {
    public static let maxShapes = 60

    public static var schema: [String: Any] { [
        "type": "object", "additionalProperties": false, "required": ["name", "shapes"],
        "properties": [
            "name": ["type": "string", "description": "A short name for the model, 1-4 words."],
            "shapes": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["kind", "x", "y", "z", "width", "depth", "height", "rotation", "hole", "color", "group"],
                "properties": [
                    "kind": ["type": "string", "enum": DesignShape.kinds],
                    "x": ["type": "number"], "y": ["type": "number"], "z": ["type": "number"],
                    "width": ["type": "number"], "depth": ["type": "number"], "height": ["type": "number"],
                    "rotation": ["type": "number"], "hole": ["type": "boolean"],
                    "color": ["type": "string"], "group": ["type": "integer"],
                ] as [String: Any],
            ] as [String: Any]],
        ] as [String: Any],
    ] }

    /// The same rules as the printer's relay, so both give the same kind of model.
    public static let system = """
    You design simple 3D-printable models for PrintDeck's Design page, from its basic shapes only.

    The build plate is 256 x 256 mm. Units are millimetres. x runs left to right, y front to back, z up; the \
    plate is z = 0. Put the model near the middle of the plate, around x = 128, y = 128.

    Every shape is a box-shaped volume: width along x, depth along y, height along z. x and y are the centre of \
    its footprint, z is its bottom. rotation turns it about the vertical axis, in degrees. The kinds fill that \
    volume like this:
    - box: a solid block.
    - cylinder: an upright round column (width and depth are its diameters).
    - sphere: a ball (or an ellipsoid when the sizes differ).
    - dome: the top half of a sphere, flat side down.
    - cone: a cone, point up.
    - pyramid: a square pyramid, point up.
    - roof: a triangular prism, its ridge along y at the top, like a house roof.
    - wedge: a ramp, rising toward -x (its tall end is at the left).
    - tube: an upright pipe; its wall is a fifth of its width.
    - torus: a ring lying flat (height is the ring's thickness).

    Solids overlap to make one object; that's how parts join, so make touching parts overlap by about 1 mm. \
    A shape with hole = true cuts away what it overlaps, but only inside a group: give the hole and the solids \
    it should cut the same group number (1, 2, ...). Shapes not in a group use group 0. Keep holes rare.

    Make it printable: everything joined into one piece, resting on the plate (the lowest z is 0), no parts \
    floating in the air, no overhangs steeper than 45 degrees where you can avoid them, walls at least 1.2 mm \
    thick. Use few shapes: 1 to 40. Give each solid a colour as "#RRGGBB" that suits the part (holes "#888888"). \
    Keep the whole model within 200 x 200 x 200 mm unless the description asks for a size.

    When you are given an earlier model and a change, return the whole model again with the change made, \
    keeping everything else as it was.
    """

    /// The conversation for a new model, or for a change to `previous` (Claude's earlier answer).
    public static func messages(prompt: String, previous: AIDesign?, previousPrompt: String?) -> [(role: String, text: String)] {
        guard let previous else { return [("user", prompt)] }
        return [("user", previousPrompt ?? "A model."), ("assistant", previous.json), ("user", "Change it: " + prompt)]
    }

    public static func requestBody(prompt: String, previous: AIDesign? = nil, previousPrompt: String? = nil) -> Data {
        ClaudeAPI.body(system: system, messages: messages(prompt: prompt, previous: previous, previousPrompt: previousPrompt), schema: schema)
    }

    /// The printer relay takes one prompt; a change carries the earlier model in it.
    public static func relayBody(prompt: String, previous: AIDesign?) -> Data {
        var p = prompt
        if let previous { p = "Here is a model as JSON:\n\(previous.json)\n\nReturn the whole model again with this change: \(prompt)" }
        return (try? JSONSerialization.data(withJSONObject: ["prompt": p, "backend": "claude"])) ?? Data()
    }

    /// Claude's JSON answer, checked and clamped like the relay does.
    public static func parse(_ text: String) throws -> AIDesign {
        guard let d = text.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            throw DesignError("Claude's answer wasn't a model. Try again.")
        }
        if let e = j["error"] as? String { throw DesignError(e) }
        let n = ClaudeAPI.number, P = Double(bedSize)
        var shapes: [AIShape] = []
        for case let s as [String: Any] in (j["shapes"] as? [Any]) ?? [] where shapes.count < maxShapes {
            guard let k = s["kind"] as? String, DesignShape.kinds.contains(k) else { continue }
            shapes.append(AIShape(kind: k, x: Float(n(s["x"], -P, 2 * P, P / 2)), y: Float(n(s["y"], -P, 2 * P, P / 2)),
                                  z: Float(n(s["z"], 0, P, 0)), width: Float(n(s["width"], 0.2, P, 10)),
                                  depth: Float(n(s["depth"], 0.2, P, 10)), height: Float(n(s["height"], 0.2, P, 10)),
                                  rotation: Float(n(s["rotation"], -360, 360, 0)), hole: (s["hole"] as? Bool) ?? false,
                                  color: hexColor(s["color"] as? String) ?? 0x3B8FE0, group: Int(n(s["group"], 0, 99, 0))))
        }
        guard !shapes.isEmpty else { throw DesignError("Claude didn't come up with any shapes. Describe it another way.") }
        let name = ((j["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return AIDesign(name: name.isEmpty ? "AI model" : String(name.prefix(40)), shapes: shapes, json: text)
    }

    static func hexColor(_ s: String?) -> UInt32? {
        guard let s, s.count == 7, s.hasPrefix("#"), let v = UInt32(s.dropFirst(), radix: 16) else { return nil }
        return v
    }

    /// The answer as Design shapes, moved so its footprint is centred at (cx, cy) on the plate. Shapes sharing a
    /// group number > 0 are combined (holes cut); the rest stay separate. Slow when there are holes: any thread.
    public static func shapes(_ m: AIDesign, centre: (Float, Float)?, progress: CSGProgress? = nil) -> [DesignShape] {
        var lo = (Float.infinity, Float.infinity), hi = (-Float.infinity, -Float.infinity), minZ = Float.infinity
        for s in m.shapes {
            let r = max(s.width, s.depth) / 2   // a turned footprint stays inside this
            lo = (min(lo.0, s.x - r), min(lo.1, s.y - r)); hi = (max(hi.0, s.x + r), max(hi.1, s.y + r)); minZ = min(minZ, s.z)
        }
        let dx = centre.map { $0.0 - (lo.0 + hi.0) / 2 } ?? 0, dy = centre.map { $0.1 - (lo.1 + hi.1) / 2 } ?? 0
        var loose: [DesignShape] = [], groups: [Int: [DesignShape]] = [:], order: [Int] = []
        for s in m.shapes {
            guard var d = DesignShape.make(kind: s.kind, size: Vec3(s.width, s.depth, s.height), x: 0, y: 0) else { continue }
            d.matrix = .translation(s.x + dx, s.y + dy, s.z - minZ + s.height / 2) * .rotation(s.rotation * .pi / 180, 0, 0, 1)
                * .scale(s.width, s.depth, s.height)
            d.hole = s.hole
            d.color = s.hole ? 0x888888 : s.color
            if s.group > 0 {
                if groups[s.group] == nil { order.append(s.group) }
                groups[s.group, default: []].append(d)
            } else if !s.hole { loose.append(d) }   // a hole outside any group would cut nothing
        }
        for g in order {
            let members = groups[g]!
            if members.count > 1, members.contains(where: { $0.hole }), let c = DesignShape.group(members, progress: progress) { loose.append(c) }
            else { loose += members.filter { !$0.hole } }
        }
        return loose
    }

    /// The printer relay's answer: {"name", "shapes", "by"} or {"error"}.
    public static func parseRelay(_ data: Data, status: Int) throws -> AIDesign {
        let text = String(decoding: data, as: UTF8.self)
        if status != 200 {
            let e = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
            throw DesignError(e ?? "The printer's AI relay answered \(status).")
        }
        return try parse(text)
    }
}
