//
//  RegistryNoResults.swift
//  Fabric Editor
//

import SwiftUI

struct RegistryNoResults: View
{
    var body: some View
    {
        VStack(spacing: 0)
        {
            Spacer()

            Text("No Results Found")
                .font(.headline)
                .foregroundStyle(.secondary)

            Spacer()
        }
    }
}
