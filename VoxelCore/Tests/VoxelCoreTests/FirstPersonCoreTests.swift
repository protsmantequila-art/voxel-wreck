import XCTest
@testable import VoxelCore

/// 锁定「屏幕右 = lookAt 视图 x 轴」这一约定，防止左右再次反转。
final class FirstPersonCoreTests: XCTestCase {
    private let yaws: [Float] = [0, 0.35, -0.8, 1.4, 3.0, -2.6]

    /// 复现 CameraMath.lookAt 的 x 轴：normalize(cross(up, eye - center))
    private func viewXAxis(yaw: Float) -> SIMD3<Float> {
        let f = FirstPersonCore.horizontalForward(yaw: yaw)
        let z = SIMD3<Float>(-f.x, -f.y, -f.z)
        let up = SIMD3<Float>(0, 1, 0)
        return SIMD3<Float>(up.y * z.z - up.z * z.y,
                            up.z * z.x - up.x * z.z,
                            up.x * z.y - up.y * z.x)
    }

    func testRightEqualsViewXAxisForAllYaws() {
        for yaw in yaws {
            let r = FirstPersonCore.right(yaw: yaw)
            let v = viewXAxis(yaw: yaw)
            XCTAssertEqual(r.x, v.x, accuracy: 1e-5, "yaw=\(yaw)")
            XCTAssertEqual(r.y, v.y, accuracy: 1e-5, "yaw=\(yaw)")
            XCTAssertEqual(r.z, v.z, accuracy: 1e-5, "yaw=\(yaw)")
        }
    }

    func testYawZeroLooksAlongPositiveZAndScreenRightIsNegativeX() {
        let f = FirstPersonCore.horizontalForward(yaw: 0)
        let r = FirstPersonCore.right(yaw: 0)
        XCTAssertEqual(f.z, 1, accuracy: 1e-5)
        XCTAssertEqual(r.x, -1, accuracy: 1e-5)
    }

    func testLookRightTurnsTowardScreenRight() {
        for yaw in yaws {
            let before = FirstPersonCore.right(yaw: yaw)
            let turned = FirstPersonCore.applyLook(yaw: yaw, pitch: 0, dx: 100, dy: 0)
            let after = FirstPersonCore.horizontalForward(yaw: turned.yaw)
            XCTAssertGreaterThan(FirstPersonCore.dot(after, before), 0, "yaw=\(yaw)")
        }
    }

    func testLookLeftTurnsAwayFromScreenRight() {
        let r = FirstPersonCore.right(yaw: 0)
        let turned = FirstPersonCore.applyLook(yaw: 0, pitch: 0, dx: -100, dy: 0)
        let after = FirstPersonCore.horizontalForward(yaw: turned.yaw)
        XCTAssertLessThan(FirstPersonCore.dot(after, r), 0)
    }

    func testStrafeRightMovesAlongScreenRight() {
        // 同时覆盖触屏摇杆、手柄左摇杆（gamepadMove.x）与键盘 D（keyStrafe）
        for yaw in yaws {
            let d = FirstPersonCore.moveDirection(yaw: yaw, strafe: 1, forwardAmount: 0)
            let r = FirstPersonCore.right(yaw: yaw)
            XCTAssertGreaterThan(FirstPersonCore.dot(d, r), 0.99, "yaw=\(yaw)")
        }
    }

    func testStrafeLeftMovesOppositeScreenRight() {
        let d = FirstPersonCore.moveDirection(yaw: 0.7, strafe: -1, forwardAmount: 0)
        let r = FirstPersonCore.right(yaw: 0.7)
        XCTAssertLessThan(FirstPersonCore.dot(d, r), -0.99)
    }

    func testForwardInputMovesAlongForward() {
        for yaw in yaws {
            let d = FirstPersonCore.moveDirection(yaw: yaw, strafe: 0, forwardAmount: 1)
            let f = FirstPersonCore.horizontalForward(yaw: yaw)
            XCTAssertGreaterThan(FirstPersonCore.dot(d, f), 0.99, "yaw=\(yaw)")
        }
    }

    func testDiagonalInputIsClamped() {
        let d = FirstPersonCore.moveDirection(yaw: 0.4, strafe: 1, forwardAmount: 1)
        let len = sqrt(FirstPersonCore.dot(d, d))
        XCTAssertEqual(len, 1, accuracy: 1e-5)
    }

    func testPitchIsClampedAndDownIsDown() {
        let up = FirstPersonCore.applyLook(yaw: 0, pitch: 0, dx: 0, dy: -1000)
        let down = FirstPersonCore.applyLook(yaw: 0, pitch: 0, dx: 0, dy: 1000)
        XCTAssertEqual(up.pitch, 1.45, accuracy: 1e-5)
        XCTAssertEqual(down.pitch, -1.45, accuracy: 1e-5)
        XCTAssertLessThan(FirstPersonCore.forward(yaw: 0, pitch: down.pitch).y, 0)
    }
}
