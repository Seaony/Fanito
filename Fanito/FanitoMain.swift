import SwiftUI

/// 程序入口。平时启动 Fanito；跑单元测试时只起一个空壳当测试宿主：不建风扇控制器、不连控制服务、
/// 不采样，也不碰用户的设置，要测的对象由测试自己创建。
@main
enum FanitoMain {
    static func main() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            FanitoTestHost.main()
        } else {
            FanitoApp.main()
        }
    }
}

/// 测试宿主：没有菜单栏、面板和后台服务。
private struct FanitoTestHost: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}
