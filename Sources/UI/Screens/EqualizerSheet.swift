import SwiftUI

/// 6-band parametric EQ, presets, Speed/Pitch & Studio Reverb, Loudness Limiter, and 0-12s crossfade sheet.
struct EqualizerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    presetStrip
                    eqSlidersCard
                    speedPitchReverbCard
                    crossfadeAndLimiterCard
                }
                .padding(16)
            }
            .background(OLEDTheme.canvas.ignoresSafeArea())
            .navigationTitle("Audio & Equalizer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        audioEngine.applyEQPreset(.flat)
                        audioEngine.setPlaybackRate(1.0)
                        audioEngine.setPitchCents(0.0)
                        audioEngine.setReverbWetDryMix(0.0)
                    }
                    .foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(accentColor)
                }
            }
        }
    }

    // MARK: - Presets

    private var presetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(EQPreset.allCases, id: \.self) { preset in
                    let isSelected = audioEngine.activeEQPreset == preset
                    Button {
                        audioEngine.applyEQPreset(preset)
                    } label: {
                        Text(preset.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? .black : .white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(isSelected ? accentColor : OLEDTheme.surfaceElevated)
                            )
                            .overlay(
                                Capsule().stroke(OLEDTheme.hairline, lineWidth: isSelected ? 0 : 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 6-Band EQ

    private var eqSlidersCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("6-Band Parametric EQ")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text("0 dB Detent")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 12) {
                ForEach(audioEngine.eqBands) { band in
                    HStack(spacing: 12) {
                        Text(band.label)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 46, alignment: .leading)

                        Slider(
                            value: Binding(
                                get: { Double(band.gainDB) },
                                set: { audioEngine.setEQGain(bandIndex: band.id, gainDB: Float($0)) }
                            ),
                            in: -12.0...12.0,
                            step: 0.5
                        )
                        .tint(accentColor)

                        Text(String(format: "%+.1f dB", band.gainDB))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(abs(band.gainDB) < 0.1 ? Color.secondary : Color.white)
                            .frame(width: 58, alignment: .trailing)
                    }
                }
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - Speed, Pitch & Studio Reverb

    private var speedPitchReverbCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Speed, Pitch & Studio Reverb")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button("Slowed + Reverb") {
                    HapticsManager.shared.selectionTick()
                    audioEngine.setPlaybackRate(0.85)
                    audioEngine.setPitchCents(-200)
                    audioEngine.setReverbWetDryMix(32)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(accentColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Speed")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    Spacer()
                    Text(String(format: "%.2fx", audioEngine.playbackRate))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(audioEngine.playbackRate) },
                        set: { audioEngine.setPlaybackRate(Float($0)) }
                    ),
                    in: 0.5...2.0,
                    step: 0.05
                )
                .tint(accentColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Pitch")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(Int(audioEngine.pitchCents)) cents")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(audioEngine.pitchCents) },
                        set: { audioEngine.setPitchCents(Float($0)) }
                    ),
                    in: -600...600,
                    step: 25
                )
                .tint(accentColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Studio Reverb")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(Int(audioEngine.reverbWetDryMix))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(audioEngine.reverbWetDryMix) },
                        set: { audioEngine.setReverbWetDryMix(Float($0)) }
                    ),
                    in: 0...60,
                    step: 2
                )
                .tint(accentColor)
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - Crossfade & Limiter

    private var crossfadeAndLimiterCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Mixing & Protection")
                .font(.headline)
                .foregroundStyle(.white)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Equal-Power Crossfade")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    Spacer()
                    Text(audioEngine.crossfadeDuration <= 0.05 ? "Gapless" : String(format: "%.1fs", audioEngine.crossfadeDuration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(accentColor)
                }
                Slider(
                    value: Binding(
                        get: { audioEngine.crossfadeDuration },
                        set: { audioEngine.setCrossfadeDuration($0) }
                    ),
                    in: 0.0...12.0,
                    step: 0.5
                )
                .tint(accentColor)
            }

            Toggle(isOn: Binding(
                get: { audioEngine.isLimiterEnabled },
                set: { audioEngine.setLimiterEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Anti-Clipping Loudness Limiter")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    Text("Prevents distortion when boosting EQ bass bands.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(accentColor)
        }
        .padding(16)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(OLEDTheme.surfaceCard)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(OLEDTheme.hairline, lineWidth: 0.5)
            )
    }
}
