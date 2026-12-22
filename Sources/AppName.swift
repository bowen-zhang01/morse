import Foundation

/// What the app is called, wherever a person reads it. The bundle has it from
/// `APP_NAME` in project.yml, the one place to change it.
///
/// The code keeps the name it came with, Termstead: the module, the helpers and
/// every identifier that finds the user's sessions, settings and passwords
/// (CLAUDE.md, "Names"). `AppNameTests` looks for one in the other's place.
let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Morse"
