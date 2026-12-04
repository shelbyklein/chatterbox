import AppKit
import SwiftUI

@MainActor
func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    precondition(actual == expected, "FAIL: \(message) (got \(actual), expected \(expected))")
}

@MainActor
func runModelTests() {
    // 1. A2UI v0.8 JSONL parsing (beginRendering + surfaceUpdate + dataModelUpdate)
    let v08 = """
    {"beginRendering":{"surfaceId":"order","root":"root","title":"Coffee Order"}}
    {"surfaceUpdate":{"surfaceId":"order","components":[{"id":"root","component":{"Column":{"children":{"explicitList":["heading","size","qty","submit"]}}}},{"id":"heading","component":{"Text":{"text":{"literalString":"Configure Drink"},"usageHint":"h2"}}},{"id":"size","component":{"MultipleChoice":{"label":{"literalString":"Size"},"selections":{"path":"/order/size"},"maxAllowedSelections":1,"options":[{"label":{"literalString":"Small"},"value":"small"},{"label":{"literalString":"Large"},"value":"large"}]}}},{"id":"qty","component":{"Slider":{"label":{"literalString":"Cups"},"value":{"path":"/order/qty"},"minValue":1,"maxValue":5,"step":1}}},{"id":"submit","component":{"Button":{"child":"submitText","primary":true,"action":{"name":"submit_order","context":[{"key":"size","value":{"path":"/order/size"}},{"key":"quantity","value":{"path":"/order/qty"}}]}}}},{"id":"submitText","component":{"Text":{"text":{"literalString":"Place Order"}}}}]}}
    {"dataModelUpdate":{"surfaceId":"order","path":"/order","contents":[{"key":"size","valueArray":["large"]},{"key":"qty","valueNumber":2}]}}
    """

    let parsed08 = A2UIParser.parse(v08, closed: true)
    precondition(parsed08.isValid, "v0.8 surface should be valid")
    assertEqual(parsed08.validMessageCount, 3, "v0.8 message count")
    guard let s08 = parsed08.primarySurface else { fatalError("Missing v0.8 primary surface") }
    assertEqual(s08.rootId, "root", "v0.8 rootId")
    assertEqual(s08.title, "Coffee Order", "v0.8 title")
    assertEqual(s08.components.count, 6, "v0.8 component count")

    let store08 = A2UIDataStore(initialData: s08.initialData)
    assertEqual(store08.value(at: "/order/qty")?.intValue, 2, "v0.8 initial qty")
    assertEqual(store08.value(at: "/order/size")?.stringArrayValue, ["large"], "v0.8 initial size")

    // User edits qty, then streaming sync arrives -> user edit must be preserved!
    store08.setValue(.number(4), at: "/order/qty")
    store08.syncInitialData(s08.initialData)
    assertEqual(store08.value(at: "/order/qty")?.intValue, 4, "user edit preserved on sync")

    if case .button(_, _, _, let action) = s08.components["submit"]?.kind, let action {
        let msg = store08.formatActionMessage(action: action, buttonLabel: "Place Order")
        assertEqual(msg, "Place Order — Size: large, Quantity: 4", "formatted action message")
    } else {
        fatalError("Missing submit button action")
    }
    print("PASS v0.8 parsing, JSON pointer binding, and action formatting")

    // 2. A2UI v0.9 / v1.0 flat components + Swift Charts data extraction
    let v09 = """
    {"createSurface":{"surfaceId":"metrics","root":"root","title":"Sprint Velocity"}}
    {"updateComponents":{"surfaceId":"metrics","components":[{"id":"root","component":"Column","children":["chart1","tabs1"]},{"id":"chart1","component":"Chart","title":"Points by Sprint","chartType":"bar","data":{"path":"/metrics/sprints"},"xKey":"sprint","yKey":"points","seriesKey":"team"},{"id":"tabs1","component":"Tabs","tabItems":[{"title":"Trend","child":"line1"},{"title":"Split","child":"donut1"}]},{"id":"line1","component":"Chart","chartType":"line","data":{"path":"/metrics/sprints"},"xKey":"sprint","yKey":"points"},{"id":"donut1","component":"Chart","chartType":"donut","data":[{"label":"iOS","value":42},{"label":"Mac","value":58}]}]}}
    {"updateDataModel":{"surfaceId":"metrics","path":"/metrics","value":{"sprints":[{"sprint":"S1","points":24,"team":"Core"},{"sprint":"S2","points":31,"team":"Core"},{"sprint":"S2","points":18,"team":"Mobile"}]}}}
    """

    let parsed09 = A2UIParser.parse(v09, closed: true)
    precondition(parsed09.isValid, "v0.9 surface should be valid")
    guard let s09 = parsed09.primarySurface else { fatalError("Missing v0.9 surface") }
    let store09 = A2UIDataStore(initialData: s09.initialData)
    if case .chart(_, let type, let dataBinding, let xKey, let yKey, let seriesKey, _, _, _, _) = s09.components["chart1"]?.kind {
        assertEqual(type, .bar, "chart1 type")
        let points = A2UIChartDatum.extract(from: store09.resolve(dataBinding), xKey: xKey, yKey: yKey, seriesKey: seriesKey)
        assertEqual(points.count, 3, "chart1 point count")
        assertEqual(points[2].label, "S2", "chart1 label")
        assertEqual(points[2].value, 18, "chart1 value")
        assertEqual(points[2].series, "Mobile", "chart1 series")
    } else {
        fatalError("chart1 not parsed as Chart")
    }
    print("PASS v0.9 flat components and Swift Charts data extraction")

    // 3. Progressive streaming ignores incomplete trailing JSON line
    let streaming = """
    {"createSurface":{"surfaceId":"s","root":"root"}}
    {"updateComponents":{"surfaceId":"s","components":[{"id":"root","component":"Text","text":"Streaming live"}]}}
    {"updateDataModel":{"surfaceId":"s","path":"/incomp
    """
    let partial = A2UIParser.parse(streaming, closed: false)
    precondition(partial.isValid, "streaming partial A2UI should remain valid")
    precondition(partial.hasIncompleteTrailingLine, "should note incomplete trailing line")
    assertEqual(partial.primarySurface?.components.count, 1, "completed components parsed")
    print("PASS progressive streaming with partial trailing line")

    // 4. Relative pointer resolution inside list template items
    assertEqual(A2UIJSONPointer.resolvePath("title", basePath: "/items/2"), "/items/2/title", "relative path")
    assertEqual(A2UIJSONPointer.resolvePath("./price", basePath: "/items/2"), "/items/2/price", "dot-relative path")
    assertEqual(A2UIJSONPointer.resolvePath("/global/tax", basePath: "/items/2"), "/global/tax", "absolute path")

    // 5. Safety caps: max 200 components & deleteSurface & invalid JSON fallback
    var manyComponents: [[String: Any]] = []
    for i in 0..<250 {
        manyComponents.append(["id": "c\(i)", "component": "Text", "text": "Item \(i)"])
    }
    let payload: [String: Any] = ["root": "c0", "components": manyComponents]
    let bigData = try! JSONSerialization.data(withJSONObject: payload)
    let bigResult = A2UIParser.parse(String(data: bigData, encoding: .utf8)!, closed: true)
    assertEqual(bigResult.primarySurface?.components.count, A2UIParser.maxComponents, "component cap enforced")

    let deleted = A2UIParser.parse("""
    {"createSurface":{"surfaceId":"s","root":"root"}}
    {"updateComponents":{"surfaceId":"s","components":[{"id":"root","component":"Text","text":"Bye"}]}}
    {"deleteSurface":{"surfaceId":"s"}}
    """)
    precondition(!deleted.isValid, "deleted surface should not be renderable")

    let garbage = A2UIParser.parse("not json at all { broken")
    precondition(!garbage.isValid, "invalid JSON should fall back cleanly")

    // 5b. Tolerant recovery from common LLM JSON typos (missing property key, trailing comma, missing closing brace, and per-component salvage)
    let typoPayload = """
    {"createSurface":{"surfaceId":"playcase-ideas","catalogId":"standard"}}
    {"updateComponents":{"surfaceId":"playcase-ideas","components":[{"id":"root","component":"Column","children":["c1","c2",]},{"id":"c1","component":"Text","text":"1. Counterpunch!","variant":"h3"},{"id":"c2","component":"Text":"A high-juice puzzler","variant":"body"}]}
    """
    let recovered = A2UIParser.parse(typoPayload, closed: true)
    precondition(recovered.isValid, "typo payload should recover cleanly")
    assertEqual(recovered.primarySurface?.rootId, "root", "recovered root defaults to root")
    assertEqual(recovered.primarySurface?.components.count, 3, "all 3 components recovered")
    if case .text(let binding, _) = recovered.primarySurface?.components["c2"]?.kind {
        assertEqual(binding.fallbackValue?.stringValue, "A high-juice puzzler", "missing text key repaired")
    } else {
        fatalError("c2 should have recovered as Text")
    }

    let damagedPayload = """
    {"createSurface":{"surfaceId":"salvage","catalogId":"standard"}}
    {"updateComponents":{"surfaceId":"salvage","components":[{"id":"root","component":"Column","children":["good","bad"]},{"id":"good","component":"Text","text":"Still renders!"},{"id":"bad","component": @@@ broken}]}}
    """
    let salvaged = A2UIParser.parse(damagedPayload, closed: true)
    precondition(salvaged.isValid, "damaged updateComponents line should salvage valid components")
    assertEqual(salvaged.primarySurface?.components.count, 2, "valid components salvaged around unparseable entry")

    // 5c. Mixed pretty-printed multi-line surfaceUpdate + single-line dataModelUpdate/beginRendering
    // with a truncated `"explicitList":[` typo (`"children":{"exp","hC","oldDbx","studio","local"]}`).
    let mixedMultilinePayload = """
    {"surfaceUpdate":{"surfaceId":"round2","components":[
    {"id":"root","component":{"Column":{"children":{"explicitList":["title","cardC","go"]}}}},
    {"id":"title","component":{"Text":{"text":{"literalString":"What's still using space"},"usageHint":"h2"}}},
    {"id":"cardC","component":{"Card":{"child":"colC"}}},
    {"id":"colC","component":{"Column":{"children":{"exp","hC","oldDbx","studio","local"]}}}},
    {"id":"hC","component":{"Text":{"text":{"literalString":"Check with you first"},"usageHint":"h3"}}},
    {"id":"oldDbx","component":{"CheckBox":{"label":{"literalString":"Old Dropbox"},"value":{"path":"/oldDropboxCheck"}}}},
    {"id":"studio","component":{"CheckBox":{"label":{"literalString":"Old Studio"},"value":{"path":"/oldStudio"}}}},
    {"id":"local","component":{"CheckBox":{"label":{"literalString":"LocalWP"},"value":{"path":"/localSites"}}}},
    {"id":"go","component":{"Button":{"child":"goText","primary":true,"action":{"name":"cleanup_round2","context":[
    {"key":"oldDropboxCheck","value":{"path":"/oldDropboxCheck"}},
    {"key":"oldStudio","value":{"path":"/oldStudio"}}]}}}},
    {"id":"goText","component":{"Text":{"text":{"literalString":"Go"}}}}
    ]}}
    {"dataModelUpdate":{"surfaceId":"round2","contents":[{"key":"oldDropboxCheck","valueBoolean":false},{"key":"oldStudio","valueBoolean":false},{"key":"localSites","valueBoolean":false}]}}
    {"beginRendering":{"surfaceId":"round2","root":"root"}}
    """
    let mixedParsed = A2UIParser.parse(mixedMultilinePayload, closed: true)
    precondition(mixedParsed.isValid, "mixed multi-line surfaceUpdate with truncated explicitList should recover cleanly")
    assertEqual(mixedParsed.primarySurface?.id, "round2", "surfaceId preserved")
    assertEqual(mixedParsed.primarySurface?.rootId, "root", "rootId from trailing beginRendering preserved")
    assertEqual(mixedParsed.primarySurface?.components.count, 10, "all 10 components recovered including colC and multi-line Button")
    if case .column(let children, _, _, _) = mixedParsed.primarySurface?.components["colC"]?.kind,
       case .explicit(let ids) = children {
        assertEqual(ids, ["hC", "oldDbx", "studio", "local"], "truncated explicitList repaired cleanly")
    } else {
        fatalError("colC should have recovered as Column with explicit children")
    }
    let mixedStore = A2UIDataStore(initialData: mixedParsed.primarySurface!.initialData)
    assertEqual(mixedStore.value(at: "/oldDropboxCheck")?.boolValue, false, "trailing dataModelUpdate applied")
    print("PASS relative pointers, 200-component cap, deleteSurface, invalid JSON fallback, and LLM typo recovery")

    // 6. SwiftUI layout & snapshot render test (including Swift Charts + cycle guard!)
    let cyclicJSON = """
    {"createSurface":{"surfaceId":"cyc","root":"a","title":"Cycle Guard"}}
    {"updateComponents":{"surfaceId":"cyc","components":[{"id":"a","component":"Column","children":["b","chart"]},{"id":"b","component":"Row","children":["a","txt"]},{"id":"txt","component":"Text","text":"Safe after cycle"},{"id":"chart","component":"Chart","chartType":"area","data":[{"label":"Mon","value":10},{"label":"Tue","value":22},{"label":"Wed","value":18}]}]}}
    """
    guard let cyclicSurface = A2UIParser.parse(cyclicJSON).primarySurface else {
        fatalError("Failed to parse cyclic surface")
    }
    let context = ReplyActionContext(state: .live, send: { _ in }, tint: .blue)
    let views: [AnyView] = [
        AnyView(A2UISurfaceView(source: v08, surface: s08, closed: true).environment(\.replyActions, context).frame(width: 520)),
        AnyView(A2UISurfaceView(source: v09, surface: s09, closed: true).environment(\.replyActions, context).frame(width: 520)),
        AnyView(A2UISurfaceView(source: cyclicJSON, surface: cyclicSurface, closed: true).environment(\.replyActions, context).frame(width: 520)),
        AnyView(A2UISurfaceView(source: mixedMultilinePayload, surface: mixedParsed.primarySurface!, closed: true).environment(\.replyActions, context).frame(width: 520)),
    ]
    for (idx, view) in views.enumerated() {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let cg = renderer.cgImage, cg.width > 100, cg.height > 40 else {
            fatalError("Failed to render SwiftUI A2UI surface #\(idx)")
        }
    }
    // 7. Narrow phone-width button rows & reply actions wrap onto new lines instead of truncating
    let buttonRowJSON = """
    {"createSurface":{"surfaceId":"wrap","root":"root","title":"Game 2 Plan"}}
    {"updateComponents":{"surfaceId":"wrap","components":[{"id":"root","component":"Column","children":["tips","row"]},{"id":"tips","component":"Text","text":"1. Run AWAY when he's above you. 2. Swing your sword early."},{"id":"row","component":"Row","spacing":8,"children":["b1","b2","b3"]},{"id":"b1","component":"Button","label":"Running it back (Game 2)","variant":"primary","action":{"name":"rematch"}},{"id":"b2","component":"Button","label":"Running a different opponent","variant":"secondary","action":{"name":"new_opp"}},{"id":"b3","component":"Button","label":"Set's over — wrap up notes","variant":"secondary","action":{"name":"done"}}]}}
    """
    guard let wrapSurface = A2UIParser.parse(buttonRowJSON).primarySurface else {
        fatalError("Failed to parse wrapping button row surface")
    }
    let narrowA2UI = ImageRenderer(content: A2UISurfaceView(source: buttonRowJSON, surface: wrapSurface, closed: true)
        .environment(\.replyActions, context).frame(width: 280).padding(12).background(Color.black))
    narrowA2UI.scale = 2
    let wideA2UI = ImageRenderer(content: A2UISurfaceView(source: buttonRowJSON, surface: wrapSurface, closed: true)
        .environment(\.replyActions, context).frame(width: 720).padding(12).background(Color.black))
    wideA2UI.scale = 2
    guard let narrowCG = narrowA2UI.cgImage, let wideCG = wideA2UI.cgImage else {
        fatalError("Failed to render wrapping A2UI comparison")
    }
    precondition(narrowCG.height > wideCG.height + 60, "Narrow A2UI button row should wrap onto multiple lines (narrow=\(narrowCG.height), wide=\(wideCG.height))")
    if let outPath = ProcessInfo.processInfo.environment["A2UI_PREVIEW_OUT"], !outPath.isEmpty {
        let rep = NSBitmapImageRep(cgImage: narrowCG)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: outPath))
        }
    }

    let replyActionsNarrow = ImageRenderer(content: MarkdownText(text: "```actions\nRunning it back (Game 2) | rematch\nRunning a different opponent | new\nSet's over — wrap up notes | done\n```")
        .environment(\.replyActions, context).frame(width: 280).padding(8))
    let replyActionsWide = ImageRenderer(content: MarkdownText(text: "```actions\nRunning it back (Game 2) | rematch\nRunning a different opponent | new\nSet's over — wrap up notes | done\n```")
        .environment(\.replyActions, context).frame(width: 720).padding(8))
    guard let actNarrowCG = replyActionsNarrow.cgImage, let actWideCG = replyActionsWide.cgImage else {
        fatalError("Failed to render wrapping ReplyActions comparison")
    }
    precondition(actNarrowCG.height > actWideCG.height + 30, "Narrow ```actions buttons should wrap instead of truncating (narrow=\(actNarrowCG.height), wide=\(actWideCG.height))")

    // Also confirm ReplyActions.containsInteractiveBlock detects both ```actions and ```a2ui
    precondition(ReplyActions.containsInteractiveBlock("Hi\n```a2ui\n{}\n```"), "detects ```a2ui")
    precondition(ReplyActions.containsInteractiveBlock("Hi\n```actions\nGo | go\n```"), "detects ```actions")
    precondition(!ReplyActions.containsInteractiveBlock("Plain reply"), "ignores plain reply")
    print("PASS SwiftUI rendering (v0.8 form, v0.9 Swift Charts, cycle guard, narrow button wrapping) & replyActions detection")
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
MainActor.assumeIsolated {
    runModelTests()
}
print("ALL A2UI TESTS PASSED")
