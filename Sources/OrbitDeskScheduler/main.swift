import OrbitDeskCore
import Foundation

do {
    try JobScheduler().tick()
} catch {
    FileHandle.standardError.write(Data("OrbitDesk scheduler unavailable\n".utf8))
    exit(1)
}
