import CiFmCore
import CoreImage.CIFilterBuiltins
import SwiftUI

struct AccountsView: View {
    @ObservedObject var coordinator: AppCoordinator
    @State private var cookieInput: String = ""
    @State private var cookieTarget: MusicSource = .soda
    @State private var cookieFeedback: String = ""

    private let ciContext = CIContext()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let qr = coordinator.activeQRSession {
                    qrPanel(qr)
                } else {
                    ForEach(MusicSource.allCases) { src in
                        providerRow(src)
                    }

                    Rectangle()
                        .fill(Color.white.opacity(0.07))
                        .frame(height: 0.5)
                        .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("手动导入 Cookie")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.68))
                            Spacer()
                            Picker("", selection: $cookieTarget) {
                                ForEach(MusicSource.allCases) { src in
                                    Text(src.shortBadge).tag(src)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 146)
                        }

                        HStack(spacing: 6) {
                            TextField("粘贴 \(cookieTarget.displayName) Cookie…", text: $cookieInput)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5.5)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))

                            Button("保存") {
                                let raw = cookieInput
                                cookieInput = ""
                                Task {
                                    cookieFeedback = await coordinator.importCookie(source: cookieTarget, cookie: raw)
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5.5)
                            .background(Color.white.opacity(cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.25 : 0.92), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .disabled(cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !cookieFeedback.isEmpty {
                            Text(cookieFeedback)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.58))
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    private func providerRow(_ src: MusicSource) -> some View {
        let status = coordinator.statuses.first(where: { $0.source == src })
        return HStack(spacing: 10) {
            Circle()
                .fill(status?.loggedIn == true ? Color(hex: "#34C759") : Color.white.opacity(0.22))
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(src.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    if status?.isVIP == true {
                        Text("VIP")
                            .font(.system(size: 8.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                Text(status?.detail ?? "未连接")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.46))
                    .lineLimit(1)
            }

            Spacer()

            if src == .netease {
                darkCapsuleButton("扫码") {
                    coordinator.startQRLogin(source: .netease)
                }
            } else if src == .qq {
                HStack(spacing: 5) {
                    darkCapsuleButton("QQ") {
                        coordinator.startQRLogin(source: .qq, loginType: "qq")
                    }
                    darkCapsuleButton("微信") {
                        coordinator.startQRLogin(source: .qq, loginType: "wx")
                    }
                }
            } else if src == .soda {
                darkCapsuleButton("读取本机登录态", prominent: true) {
                    Task {
                        cookieFeedback = await coordinator.importLocalSodaSession()
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
        )
    }

    private func darkCapsuleButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(prominent ? .black : .white.opacity(0.85))
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule().fill(prominent ? Color.white.opacity(0.92) : Color.white.opacity(0.10))
            )
    }

    private func qrPanel(_ qr: QRLoginSession) -> some View {
        VStack(spacing: 10) {
            Text("\(qr.source.displayName) 扫码登录")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)

            if let qrURL = qr.qrURL, !qrURL.isEmpty, let img = generateQRCode(from: qrURL) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 136, height: 136)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
            } else if let imgURLStr = qr.qrImage, let url = URL(string: imgURLStr) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFit().frame(width: 136, height: 136)
                    } else {
                        ProgressView().frame(width: 136, height: 136)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
            }

            Text(coordinator.qrStatusText)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.68))

            darkCapsuleButton("取消") {
                coordinator.cancelQRLogin()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private func generateQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 136, height: 136))
    }
}
