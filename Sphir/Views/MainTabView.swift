//
//  MainTabView.swift
//  Sphir
//
//  Bottom bar: Home (the dashboard) and Spaces (formerly the Groups tab).
//  Spaces is shared with other people, so it sits apart from the user's own
//  My clips / Cards / Collections.
//

import SwiftUI

struct MainTabView: View {

    enum Tab: CaseIterable {
        case home, spaces

        var title: String {
            switch self {
            case .home: return "Home"
            case .spaces: return "Spaces"
            }
        }

        var systemImage: String {
            switch self {
            case .home: return "house"
            case .spaces: return "person.3"
            }
        }
    }

    @State private var selection: Tab = .home

    var body: some View {
        TabView(selection: $selection) {
            DashboardView()
                .tabItem { Label(LocalizedStringKey(Tab.home.title), systemImage: Tab.home.systemImage) }
                .tag(Tab.home)

            SpacesView()
                .tabItem { Label(LocalizedStringKey(Tab.spaces.title), systemImage: Tab.spaces.systemImage) }
                .tag(Tab.spaces)
        }
        .tint(SphirColor.taupe)
    }
}

/// Spaces have no backend yet: real accounts see an empty state; the sample
/// spaces exist only for the mock UI-test experience.
struct SpacesView: View {
    var body: some View {
        VStack(spacing: 0) {
            Text("Spaces")
                .font(SphirFont.heading(20, weight: .bold))
                .foregroundColor(SphirColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

            ScrollView {
                Group {
                    if ProcessInfo.processInfo.arguments.contains("UITEST") {
                        GroupsView(groups: SphirGroup.mockGroups)
                    } else {
                        EmptyStateView(
                            icon: "person.3",
                            title: "No spaces yet",
                            message: "Spaces you create or join will appear here."
                        )
                        .padding(.top, 40)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        }
        .background(SphirColor.background.ignoresSafeArea())
    }
}

#Preview {
    MainTabView()
        .environmentObject(AppStore())
        .environmentObject(NavigationRouter())
        .environmentObject(AuthSession())
}
