import SwiftUI

/// Every OpenAI dictation request on this device, with what it cost.
struct OpenAIRequestHistoryView: View {
    let onOpen: (OpenAIRequest.ID) -> Void
    private let log = OpenAIRequestLog.shared
    @Environment(\.showsSettingsHelp) private var showsHelp

    var body: some View {
        List {
            Section {
                VStack(spacing: 0) {
                    SettingsValue("Requests", log.requests.count.formatted())
                    Divider().padding(.leading, 14)
                    SettingsValue("Estimated cost", log.totalCost.formattedAsDictationCost)
                    Divider().padding(.leading, 14)
                    SettingsClearRow(title: "Clear request history", options: [("Clear all", { log.clear() })])
                }
                .listRowInsets(EdgeInsets())
                if showsHelp {
                    Text("Costs are estimates from audio length and OpenAI's per-minute price. Your OpenAI usage page has the real bill, and clearing this list doesn't change it. Requests OpenAI refused cost nothing; ones it was too slow to answer are counted, since they may still be billed. Recordings you cancel aren't listed. The newest \(OpenAIRequestLog.limit) are kept.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .listRowBackground(SettingsColors.group)
            Section {
                ForEach(log.requests) { request in
                    Button { onOpen(request.id) } label: {
                        OpenAIRequestRow(request: request)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { log.remove(at: $0) }
            }
            .listRowBackground(SettingsColors.group)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(10)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, 12, for: .scrollContent)
        .contentMargins(.vertical, 2, for: .scrollContent)
    }
}

private struct OpenAIRequestRow: View {
    let request: OpenAIRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let transcript = request.transcript {
                Text(transcript)
                    .lineLimit(2)
            } else {
                Text(request.error ?? "")
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            if request.fellBack == true {
                Label("OpenAI failed, so on-device speech was used", systemImage: "iphone")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Text("\(request.mode.title) · \(request.audioSeconds.formatted(.number.precision(.fractionLength(1)))) s · \(request.cost.formattedAsDictationCost)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(request.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}

/// One request: what came back, and everything that was sent.
struct OpenAIRequestDetail: View {
    let request: OpenAIRequest

    var body: some View {
        SettingsGroup {
            if let transcript = request.transcript {
                text(transcript)
            } else {
                text(request.error ?? "").foregroundStyle(.red)
            }
            if request.fellBack == true, let error = request.error {
                VStack(alignment: .leading, spacing: 0) {
                    text(error).foregroundStyle(.orange)
                    SettingsNote("The words above came from Apple's on-device speech instead.")
                        .padding(.bottom, 12)
                }
            }
        }
        SettingsGroup {
            SettingsValue("When", request.date.formatted(date: .abbreviated, time: .standard))
            SettingsValue("Mode", request.mode.title)
            SettingsValue("Model", request.model)
            if let languages = request.languages {
                SettingsValue("Languages", OpenAIDictationLanguage.summary(of: languages))
            }
            SettingsValue("Audio", "\(request.audioSeconds.formatted(.number.precision(.fractionLength(1)))) s")
            SettingsValue("Estimated cost", request.cost.formattedAsDictationCost)
            SettingsValue("Time to text", "\(request.latency.formatted(.number.precision(.fractionLength(1)))) s")
            if request.mode == .live {
                SettingsValue("Delay", request.delay?.title ?? "Model default")
            }
        }
        if request.prompt.isEmpty && request.keywords.isEmpty {
            SettingsNote("Sent without a prompt or keywords.")
        } else {
            SettingsGroup {
                if !request.prompt.isEmpty { SettingsValue("Prompt", request.prompt) }
                if !request.keywords.isEmpty { SettingsValue("Keywords", request.keywords.joined(separator: "\n")) }
            }
        }
    }

    private func text(_ text: String) -> some View {
        Text(text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
    }
}
