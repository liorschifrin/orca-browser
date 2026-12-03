import SwiftUI

/// Every OpenAI dictation request on this device, with what it cost.
struct OpenAIRequestHistoryView: View {
    private let log = OpenAIRequestLog.shared
    @State private var isConfirmingClear = false

    var body: some View {
        List {
            if log.requests.isEmpty {
                ContentUnavailableView(
                    "No requests yet",
                    systemImage: "waveform",
                    description: Text("Dictate with OpenAI and each request shows up here.")
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    LabeledContent("Requests", value: log.requests.count.formatted())
                    LabeledContent("Estimated cost", value: log.totalCost.formattedAsDictationCost)
                } footer: {
                    Text("Costs are estimates from audio length and OpenAI's per-minute price for the model. Your OpenAI usage page has the real bill. Requests OpenAI refused cost nothing; ones it was too slow to answer are counted, since they may still be billed, and recordings you cancel before releasing aren't listed. Incognito never uses OpenAI. The newest \(OpenAIRequestLog.limit) are kept.")
                }
                Section {
                    ForEach(log.requests) { request in
                        NavigationLink {
                            OpenAIRequestDetailView(request: request)
                        } label: {
                            OpenAIRequestRow(request: request)
                        }
                    }
                    .onDelete { log.remove(at: $0) }
                }
            }
        }
        .navigationTitle("Request history")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !log.requests.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear", role: .destructive) { isConfirmingClear = true }
                }
            }
        }
        .confirmationDialog("Clear request history", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear request history", role: .destructive) { log.clear() }
        } message: {
            Text("This only clears the list in Orca. It doesn't change your OpenAI usage.")
        }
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

private struct OpenAIRequestDetailView: View {
    let request: OpenAIRequest

    var body: some View {
        Form {
            Section {
                if let transcript = request.transcript {
                    Text(transcript).textSelection(.enabled)
                } else {
                    Text(request.error ?? "").foregroundStyle(.red).textSelection(.enabled)
                }
            } header: {
                Text(request.transcript == nil ? "Error" : request.fellBack == true ? "Text (on-device)" : "Text")
            }
            if request.fellBack == true, let error = request.error {
                Section {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                } header: {
                    Text("What went wrong with OpenAI")
                } footer: {
                    Text("The words above came from Apple's on-device speech instead.")
                }
            }
            Section("Request") {
                LabeledContent("When", value: request.date.formatted(date: .abbreviated, time: .standard))
                LabeledContent("Mode", value: request.mode.title)
                LabeledContent("Model", value: request.model)
                if let languages = request.languages {
                    LabeledContent("Languages", value: OpenAIDictationLanguage.summary(of: languages))
                }
                LabeledContent("Audio", value: "\(request.audioSeconds.formatted(.number.precision(.fractionLength(1)))) s")
                LabeledContent("Estimated cost", value: request.cost.formattedAsDictationCost)
                LabeledContent("Time to text", value: "\(request.latency.formatted(.number.precision(.fractionLength(1)))) s")
                if request.mode == .live {
                    LabeledContent("Delay", value: request.delay?.title ?? "Model default")
                }
            }
            Section("Context sent") {
                if request.prompt.isEmpty && request.keywords.isEmpty {
                    Text("No prompt or keywords").foregroundStyle(.secondary)
                }
                if !request.prompt.isEmpty {
                    LabeledContent("Prompt") { Text(request.prompt).textSelection(.enabled) }
                }
                if !request.keywords.isEmpty {
                    LabeledContent("Keywords") {
                        Text(request.keywords.joined(separator: "\n"))
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle(request.date.formatted(date: .omitted, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
    }
}
