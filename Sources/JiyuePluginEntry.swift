import Foundation
import GnoixPluginKit

/// 己阅 v2：基于 Aminark/legado-ios（GPL-3.0）二创，非官方版。
@objc(JiyuePluginEntry)
@MainActor
public final class JiyuePluginEntry: NSObject, GnoixPluginEntryPoint {
    public static func register() {
        ModuleRegistry.shared.register(
            RegisteredModule(
                descriptor: JiyueModule.descriptor,
                capabilities: JiyueModule.capabilities,
                makeModule: { JiyueModule() }
            )
        )
    }
}
