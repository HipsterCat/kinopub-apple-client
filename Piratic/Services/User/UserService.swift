import Foundation
import KinoPubBackend

protocol UserService: Sendable {
  func fetchUserData() async throws -> UserData
}

protocol UserServiceProvider {
  var userService: UserService { get set }
}

struct UserServiceMock: UserService {
  func fetchUserData() async throws -> UserData {
    return UserData.mock()
  }
}
