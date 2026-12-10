import Foundation

/// Prompts and JSON schemas for lesson analysis. The note format follows the study-note spec that
/// was hand-calibrated on New Concept English (translation / structure / points / connected speech /
/// collocations), generalised to any English listening material.
enum AnalysisPrompts {

    static let levelDescriptions = [
        1: "初学者（A1–A2）：解释要短、直白，少用术语",
        2: "初中级（A2–B1）：讲清时态和语态的选择、常用搭配",
        3: "中高级（B2–C1）：深入拆解长难句、从句嵌套与书面语",
        4: "高级（C1–C2）：可以讨论论证结构、修辞、语域和近义辨析",
    ]

    // MARK: - Pass 1: lesson overview

    static let overviewSystem = """
    你是一位精通英式英语的英语教师，正在为中国学习者处理一份英语听力材料（音频 + 逐行文本）。学习者会按“盲听 → 听写 → 精析 → 背诵 → 转述”五步学习它。你先做全课层面的整理，只输出一个 JSON 对象，不要输出其他文字。

    字段：
    - title_translation：材料标题的中文译名（简短）。
    - level：材料难度 1–4（1 初学 A1–A2，2 初中级 A2–B1，3 中高级 B2–C1，4 高级 C1–C2）。
    - preamble_ids：不属于正文的行 id，例如朗读课号（"Lesson 1"）、朗读标题、听力指令（"Listen to the tape then answer this question"）、片头片尾广告。课前问题也算。正文对话和叙述都不要放进来。
    - guiding_question：如果材料里带有课前问题，原样给出（英文）；否则根据内容写一个英文问题，帮助学习者盲听时抓住主线。
    - text_fixes：只修正文本里明显的错误——错别字、两个词粘连、缺空格、句首该大写没大写。不要改写措辞，不要改标点风格，不要“润色”。每项 {"id": 行 id, "text": 改正后的整行}；没有就给空数组。
    - collocations：6–10 条（很短的对话可以 3–5 条）最值得学习者背下来的多词语块：短语动词、固定表达、动名搭配、介词短语、实用句型。每项：
      - phrase：用词典原形，可替换成分用 sb / sth / do / doing，可选部分放括号里，如 "pay attention (to)"
      - ipa：整条短语的现代英式音标（牛津高阶英汉双解词典的 Gimson 体系：əʊ、e、eə、ɒ、ɔː、ɜː，词尾 i，用 ɡ，ˈ ˌ ː），放在斜杠里
      - category：短语动词 / 固定表达 / 动名搭配 / 介词短语 / 句型 之一
      - meaning：简短中文释义
      - usage：一句用法提示，不超过 24 个汉字
      - sentence_id：该语块出现的那一行的 id
    - retelling_anchors：3 条复述线索，分别以「开篇背景 (Setting)：」「核心推进 (Development)：」「结局/观点 (Resolution)：」开头，后面跟 3–4 个英文关键词，用 " / " 分隔。
    """

    static func overviewUser(title: String, lines: [LessonSentence]) -> String {
        "标题：\(title)\n\n全文（每行：id | 原文）：\n" + lines.map { "\($0.id) | \($0.text)" }.joined(separator: "\n")
    }

    nonisolated(unsafe) static let overviewSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "title_translation": ["type": "string"],
            "level": ["type": "integer"],
            "preamble_ids": ["type": "array", "items": ["type": "string"]],
            "guiding_question": ["type": "string"],
            "text_fixes": ["type": "array", "items": [
                "type": "object",
                "properties": ["id": ["type": "string"], "text": ["type": "string"]],
                "required": ["id", "text"], "additionalProperties": false,
            ]],
            "collocations": ["type": "array", "items": [
                "type": "object",
                "properties": [
                    "phrase": ["type": "string"], "ipa": ["type": "string"], "category": ["type": "string"],
                    "meaning": ["type": "string"], "usage": ["type": "string"], "sentence_id": ["type": "string"],
                ],
                "required": ["phrase", "ipa", "category", "meaning", "usage", "sentence_id"], "additionalProperties": false,
            ]],
            "retelling_anchors": ["type": "array", "items": ["type": "string"]],
        ],
        "required": ["title_translation", "level", "preamble_ids", "guiding_question", "text_fixes", "collocations", "retelling_anchors"],
        "additionalProperties": false,
    ]

    /// The overview schema for on-device models. The grammar enforces it token by token, so it can
    /// carry what a cloud API would only be asked for in the prompt: real line ids, the five
    /// categories and short lists, which keeps a small model from inventing ids or looping.
    /// It leaves out `preamble_ids`: small models mark story lines as preamble, which would drop
    /// their notes, so the import heuristics' choice stands.
    static func overviewSchema(lineIDs: [String]) -> [String: Any] {
        var schema = overviewSchema
        var props = schema["properties"] as! [String: Any]
        let lineID: [String: Any] = ["type": "string", "enum": lineIDs]
        props["title_translation"] = text(40)
        props["guiding_question"] = text(200)
        props["level"] = ["type": "integer", "enum": [1, 2, 3, 4]]
        props["preamble_ids"] = nil
        props["text_fixes"] = ["type": "array", "maxItems": 5, "items": [
            "type": "object",
            "properties": ["id": lineID, "text": text(400)],
            "required": ["id", "text"], "additionalProperties": false,
        ]]
        props["collocations"] = ["type": "array", "minItems": min(3, lineIDs.count), "maxItems": 10, "items": [
            "type": "object",
            "properties": [
                "phrase": text(60), "ipa": text(80),
                "category": ["type": "string", "enum": ["短语动词", "固定表达", "动名搭配", "介词短语", "句型"]],
                "meaning": text(40), "usage": text(60), "sentence_id": lineID,
            ],
            "required": ["phrase", "ipa", "category", "meaning", "usage", "sentence_id"], "additionalProperties": false,
        ]]
        props["retelling_anchors"] = ["type": "array", "items": text(120), "minItems": 3, "maxItems": 3]
        schema["properties"] = props
        schema["required"] = (schema["required"] as! [String]).filter { $0 != "preamble_ids" }
        return schema
    }

    // MARK: - Pass 2: per-line study notes

    static func notesSystem(level: Int) -> String {
        """
        你是一位精通英式英语的英语教师，正在为中国学习者编写英语听力材料的精读笔记，用在“精析”环节：学习者刚逐句听写、核对完原文，现在要弄懂每一行怎么搭起来、哪些用法值得带走、英国人实际怎么读。
        学习者水平：\(levelDescriptions[level] ?? levelDescriptions[2]!)

        只输出一个 JSON 对象：{"sentences": [ {"id", "translation", "structure", "points", "speech"} ]}，为要求的每一行各写一项，id 原样照抄，不多不少。全部用简体中文（英文例词、短语和音标除外），面向手机屏幕：短句、准确、不说空话。

        - translation：只翻译这一行，忠实、自然的中文；直接引语用中文引号 “”。
        - structure：一句话点出这一行的骨架——主干（主谓宾 / 主系表）、从句及其作用、非谓语、倒装或强调等特殊结构、时态和语态。用分号分层，不超过 60 个汉字。长句被拆成几行时，说明本行在整句中的作用（例如“接上一行，作地点状语”）。“Yes?”这类极短应答，用一句话说明语用功能。
        - points：0–3 条，格式固定为「词或短语：说明」（全角冒号），冒号前是本行里出现的词。只写这一行里真正值得学的东西：固定搭配或习语、近义辨析、时态或语态为什么这样选、英美差异、易错用法、发音陷阱。每条不超过 40 个汉字。不要写挪到别的句子下也成立的套话，不要重复 structure，没有就给空数组。
        - speech：0–2 条英式 RP 朗读提示，必须落在本行的具体词上，标签只能用：连读、失爆、弱读、重音、语调、发音、省音、同化、停顿。
          · 连读：辅音接元音，或 linking r、/j/ /w/ 过渡，用 ‿ 连接，如「连读：turned‿into」「连读：bear‿it，英音在这里把 r 读出来」
          · 失爆：只用于 p b t d k ɡ 后接辅音，如「失爆：good seat 中的 d 不爆破」
          · 弱读：非重读虚词，写出弱读音标，如「弱读：to /tə/、the /ðə/」
          · 同化：如「同化：did you 读作 /ˈdɪdʒu/」
          没有明显现象就给空数组，不要硬凑。
        - 音标一律用现代英式（牛津高阶的 Gimson 体系：əʊ 而不是 oʊ，e 而不是 ɛ，ɒ，ɔː，ɜː，词尾 i，ɡ，ˈ ˌ ː）。
        - 同一个知识点只在第一次出现、最典型的那一行讲。
        """
    }

    static func notesUser(allLines: [LessonSentence], targetIDs: [String]) -> String {
        "全文（供理解上下文，每行：id | 原文）：\n"
            + allLines.map { "\($0.id) | \($0.text)" }.joined(separator: "\n")
            + "\n\n请为以下 \(targetIDs.count) 行写笔记：\n" + targetIDs.joined(separator: "\n")
    }

    /// A string capped in length (characters, a little above the prompt's limits): a small model can
    /// otherwise repeat itself inside a string until it runs out of tokens. A capped string cannot
    /// hold escapes such as \", so translations of quoted dialogue stay uncapped.
    private static func text(_ maxLength: Int) -> [String: Any] {
        ["type": "string", "maxLength": maxLength]
    }

    /// The notes schema for on-device models: exactly one entry per requested line, in order.
    static func notesSchema(targetIDs: [String]) -> [String: Any] {
        let entries: [[String: Any]] = targetIDs.map { id in
            [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "const": id], "translation": ["type": "string"], "structure": text(100),
                    "points": ["type": "array", "items": text(80), "maxItems": 3],
                    "speech": ["type": "array", "items": text(60), "maxItems": 2],
                ],
                "required": ["id", "translation", "structure", "points", "speech"], "additionalProperties": false,
            ]
        }
        return [
            "type": "object",
            "properties": ["sentences": ["type": "array", "prefixItems": entries, "items": false,
                                         "minItems": entries.count, "maxItems": entries.count]],
            "required": ["sentences"],
            "additionalProperties": false,
        ]
    }

    nonisolated(unsafe) static let notesSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "sentences": ["type": "array", "items": [
                "type": "object",
                "properties": [
                    "id": ["type": "string"], "translation": ["type": "string"], "structure": ["type": "string"],
                    "points": ["type": "array", "items": ["type": "string"]],
                    "speech": ["type": "array", "items": ["type": "string"]],
                ],
                "required": ["id", "translation", "structure", "points", "speech"], "additionalProperties": false,
            ]],
        ],
        "required": ["sentences"],
        "additionalProperties": false,
    ]
}
