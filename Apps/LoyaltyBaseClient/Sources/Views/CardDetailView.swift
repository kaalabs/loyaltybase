import LoyaltyBaseCore
import SwiftUI

struct CardDetailView: View {
    let card: CardSyncDTO
    let imageData: Data?

    @State private var showCheckoutBarcode = false
    @State private var copiedNumber = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                renderedCardPreview
                    .onTapGesture {
                        showCheckoutBarcode = true
                    }

                Button {
                    showCheckoutBarcode = true
                } label: {
                    Label(
                        card.template == .qrCode ? "Show Checkout QR Code" : "Show Checkout Barcode",
                        systemImage: card.template == .qrCode ? "qrcode.viewfinder" : "barcode.viewfinder"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                VStack(alignment: .leading, spacing: 12) {
                    detailField(label: "Program", value: card.programName)
                    detailField(label: "Member", value: card.memberName)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(card.template == .qrCode ? "QR Code" : "Card Number")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text(card.displayNumber)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                            Spacer()
                            Button(copiedNumber ? "Copied" : "Copy") {
                                UIPasteboard.general.string = card.displayNumber
                                copiedNumber = true
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.bordered)
                        }
                    }

                    if let expiry = card.expiryDisplay {
                        detailField(label: "Expires", value: expiry)
                    }

                    if !card.note.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Copy.privateNote)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(card.note)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(card.programName)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showCheckoutBarcode) {
            CheckoutBarcodeSheet(card: card)
        }
    }

    @ViewBuilder
    private var renderedCardPreview: some View {
        let aspect = printCardWidthMillimetres / printCardHeightMillimetres
        Group {
            if let rendered = renderCardPreview() {
                Image(uiImage: UIImage(cgImage: rendered))
                    .resizable()
                    .scaledToFit()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color.secondary.opacity(0.15))
                    VStack(spacing: 8) {
                        Image(systemName: "creditcard")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(Copy.imageMissing)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .aspectRatio(aspect, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }

    private func renderCardPreview() -> CGImage? {
        guard let imageData, let artwork = decodeImage(imageData) else {
            return nil
        }
        let face = CardFace(
            image: artwork,
            memberName: card.memberName,
            expiryDisplay: card.expiryDisplay,
            displayNumber: card.displayNumber,
            template: card.template
        )
        return renderCard(face, pixelsPerMillimetre: 12)
    }

    private func detailField(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body)
                .textSelection(.enabled)
        }
    }
}
