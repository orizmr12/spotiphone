import SwiftUI

/// 32-bar real-time SwiftUI Canvas FFT visualizer with asymmetric attack/decay smoothing.
struct SpectrumVisualizerView: View {
    let magnitudes: [Float]
    let isPlaying: Bool
    let isVisualRenderingActive: Bool
    var accentColor: Color = OLEDTheme.accentDefault

    @State private var smoothedBars: [Float] = Array(repeating: 0.04, count: FFTProcessor.binCount)

    var body: some View {
        Canvas { context, size in
            let count = smoothedBars.count
            guard count > 0, size.width > 0, size.height > 0 else { return }

            let spacing: CGFloat = 3
            let totalSpacing = spacing * CGFloat(count - 1)
            let barWidth = max(2, (size.width - totalSpacing) / CGFloat(count))
            let minBarHeight: CGFloat = 3

            for index in 0..<count {
                let value = CGFloat(min(1.0, max(0.0, smoothedBars[index])))
                let barHeight = max(minBarHeight, value * size.height)
                let x = CGFloat(index) * (barWidth + spacing)
                let y = size.height - barHeight

                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)
                let barColor = accentColor.opacity(0.45 + 0.55 * Double(value))
                context.fill(path, with: .color(barColor))
            }
        }
        .onChange(of: magnitudes) { _, incoming in
            updateSmoothedBars(with: incoming)
        }
        .onChange(of: isVisualRenderingActive) { _, active in
            if !active {
                smoothedBars = Array(repeating: 0.04, count: FFTProcessor.binCount)
            }
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing {
                smoothedBars = Array(repeating: 0.04, count: FFTProcessor.binCount)
            }
        }
    }

    private func updateSmoothedBars(with incoming: [Float]) {
        guard isPlaying, isVisualRenderingActive else {
            smoothedBars = Array(repeating: 0.04, count: FFTProcessor.binCount)
            return
        }

        let attack: Float = 0.65
        let decay: Float = 0.18
        var next = smoothedBars

        for index in 0..<min(next.count, incoming.count) {
            let target = max(0.04, min(1.0, incoming[index]))
            let current = next[index]
            let coeff = target > current ? attack : decay
            next[index] = current + (target - current) * coeff
        }
        smoothedBars = next
    }
}
