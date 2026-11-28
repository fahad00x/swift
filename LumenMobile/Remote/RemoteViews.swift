import SwiftUI

/// Settings → التشغيل → «ريموت الآيفون»: the iPad shows a code, the iPhone types it.
struct RemoteSettingsPage: View {
    var body: some View {
        Form {
            if RemoteHost.isSupported { RemoteHostSections() } else { RemoteClientSections() }
        }
        // On the page: on a Section it would run whenever one of its rows goes away.
        .onDisappear {
            if RemoteHost.isSupported { RemoteHost.shared.endPairing() } else { RemoteClient.shared.cancelPairing() }
        }
        .navigationTitle("ريموت الآيفون")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RemoteHostSections: View {
    private let host = RemoteHost.shared

    var body: some View {
        Section {
            if let code = host.pairingCode {
                Text(RemoteLink.spaced(code))
                    .font(.system(.title, design: .monospaced).weight(.bold))
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                Button("إلغاء", role: .cancel) { host.endPairing() }
            } else {
                if host.justPaired { Label("تم ربط الآيفون", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Button("ربط آيفون") { host.beginPairing() }
            }
            if host.networkProblem {
                Text("تعذّر استخدام الشبكة المحلية. تأكد من السماح لـ Lumen بها في إعدادات الآيباد.").foregroundStyle(.red)
            }
        } footer: {
            Text("اكتب الرمز على الآيفون من: الإعدادات ← التشغيل ← ريموت الآيفون. لازم الجهازان على نفس شبكة Wi‑Fi، ولا يحتاجان نفس حساب iCloud.")
        }
        if host.hasPairing {
            Section {
                LabeledContent("المتصل الآن", value: "\(host.connectedCount)")
                Button("إلغاء ربط كل الأجهزة", role: .destructive) { host.forgetAll() }
            }
        }
    }
}

private struct RemoteClientSections: View {
    private let client = RemoteClient.shared
    @State private var code = ""

    var body: some View {
        if client.isPaired {
            Section {
                LabeledContent("الآيباد", value: client.isConnected ? "متصل" : "غير متصل")
                Button("إلغاء الربط", role: .destructive) { client.forget() }
            } footer: {
                Text("يظهر شريط التحكم أسفل الشاشة لما يشتغل فيديو على الآيباد، وLumen مفتوح على الجهازين.")
            }
        } else {
            Section {
                TextField("XXXX-XXXX-XXXX", text: $code)
                    .font(.system(.title2, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .environment(\.layoutDirection, .leftToRight)
                Button("ربط") { client.pair(code: code) }
                    .disabled(RemoteLink.normalized(code).count != 12 || client.pairingStep == .searching)
                if client.pairingStep == .searching { ProgressView("جارٍ البحث عن الآيباد…") }
                if client.pairingStep == .failed {
                    Text("ما تم الربط. تأكد من الرمز، ومن نفس الشبكة، ومن السماح لـ Lumen بالشبكة المحلية.").foregroundStyle(.red)
                }
            } footer: {
                Text("الرمز على الآيباد من: الإعدادات ← التشغيل ← ريموت الآيفون ← ربط آيفون.")
            }
        }
    }
}

/// iPhone: what the iPad is playing, above the tab bar.
struct RemoteBar: View {
    private let client = RemoteClient.shared

    var body: some View {
        if client.isConnected, let state = client.state, let title = state.title {
            HStack(spacing: 14) {
                Image(systemName: "ipad.landscape").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let subtitle = state.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    button("gobackward.\(Int(state.skip))", "ترجيع") { client.skip(forward: false) }
                    button(state.paused ? "play.fill" : "pause.fill", state.paused ? "تشغيل" : "إيقاف") { client.togglePause() }
                    button("goforward.\(Int(state.skip))", "تقديم") { client.skip(forward: true) }
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                ProgressView(value: min(state.position, max(state.duration, 1)), total: max(state.duration, 1))
                    .padding(.horizontal, 18)
                    .environment(\.layoutDirection, .leftToRight)
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.regularMaterial))
            .padding(.horizontal, 12)
            .padding(.bottom, 64)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
