import Foundation

#if CHATTERBOX_HEADLESS
/// On the MacBook: asks the Studio for news for the main threads here (MainNews.swift). The
/// Studio never reaches in: this Mac opens the connection, decides which thread is main, and
/// writes the message itself.
@MainActor enum MainNewsCollector {
    /// How long the Studio may hold a question. Also how old its list of main threads can get.
    static let hold = 20
    private static var task: Task<Void, Never>?

    static func start(_ model: DaemonContext, link: StudioAgentsForwarder = StudioAgentsForwarder()) {
        task?.cancel()
        task = Task {
            var pause = 5
            while !Task.isCancelled {
                do {
                    try await once(model, link)
                    pause = 5
                } catch {
                    // A Studio from before this: no use asking every minute.
                    let old = ["unsupported_operation", "permission_denied"].contains(error.localizedDescription)
                    try? await Task.sleep(for: .seconds(old ? 600 : pause))
                    pause = min(60, pause * 2)
                }
            }
            link.close()
        }
    }

    /// One question, and what became of the news it brought. An answer that's lost is asked for
    /// again: the Studio offers the same news, and receiveNews knows it.
    private static func once(_ model: DaemonContext, _ link: StudioAgentsForwarder) async throws {
        let reply = try await link.request("news.next", ["mains": try .value(model.mainReports()), "ready": .bool(!model.newsBusy),
                                                         "hold": .number(Double(model.newsBusy ? 3 : hold))], seconds: Double(hold) + 15)
        guard let news = reply["news"] else { return }
        let delivery = try news.decode(MainNewsDelivery.self)
        let result = model.receiveNews(delivery)
        _ = try await link.request("news.answer", ["id": .string(delivery.id.uuidString), "result": try .value(result)])
    }
}
#endif
