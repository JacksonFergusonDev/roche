/// Where a command-line app group came from: the app that started it and the project it's working in. Parts that
/// aren't known are nil and left out of the text; Roche never guesses them.
public struct ProcessOrigin: Codable, Sendable, Equatable {
    /// The app the group was started from, such as "Terminal".
    public var app: String?
    /// The app accounts for half to most of the group's memory, not nearly all of it.
    public var mostlyApp: Bool
    /// The project folder's name, with the worktree when it's one.
    public var project: String?
    public var mostlyProject: Bool
    /// How many projects the group is spread over, when none of them holds half of it.
    public var projectCount: Int?

    public init(
        app: String? = nil, mostlyApp: Bool = false, project: String? = nil, mostlyProject: Bool = false,
        projectCount: Int? = nil
    ) {
        self.app = app
        self.mostlyApp = mostlyApp
        self.project = project
        self.mostlyProject = mostlyProject
        self.projectCount = projectCount
    }

    /// "my-app, from Terminal", the short form that goes beside a name in a notification.
    public var brief: String? {
        var parts: [String] = []
        if let project {
            parts.append(mostlyProject ? "mostly \(project)" : project)
        } else if let projectCount {
            parts.append("\(projectCount) projects")
        }
        if let app { parts.append("\(mostlyApp ? "mostly " : "")from \(app)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "my-app, started from Terminal", or nil when nothing is known.
    public var summary: String? {
        var parts: [String] = []
        if let project {
            parts.append(mostlyProject ? "mostly \(project)" : project)
        } else if let projectCount {
            parts.append("spread over \(projectCount) projects")
        }
        if let app { parts.append("\(mostlyApp ? "mostly " : "")started from \(app)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
