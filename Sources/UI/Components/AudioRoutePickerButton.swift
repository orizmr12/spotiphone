import AVKit
import SwiftUI
import UIKit

/// Native audio-only AirPods / AirPlay / Bluetooth output route switcher wrapping AVRoutePickerView.
struct AudioRoutePickerButton: UIViewRepresentable {
    var tintColor: Color = .white
    var activeTintColor: Color = OLEDTheme.accentDefault

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = UIColor(tintColor)
        picker.activeTintColor = UIColor(activeTintColor)
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.prioritizesVideoDevices = false
        uiView.tintColor = UIColor(tintColor)
        uiView.activeTintColor = UIColor(activeTintColor)
    }
}
