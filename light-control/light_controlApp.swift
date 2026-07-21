//
//  light_controlApp.swift
//  light-control
//
//  Created by Vitalii Yeromin on 21.07.2026.
//

import SwiftUI

@main
struct light_controlApp: App {
    @State private var viewModel = LightViewModel(device: SP110EDevice())

    var body: some Scene {
        MenuBarExtra("Light Control", systemImage: "lightbulb.fill") {
            MenuBarPanel(viewModel: viewModel)
        }
        .menuBarExtraStyle(.window)
    }
}
