// Sends one command to a `make testbuild` copy of OruCommand. See Sources/OruCommand/DebugTools.swift.
import Foundation

DistributedNotificationCenter.default().postNotificationName(
    .init("io.nesin.OruCommand.debug"), object: CommandLine.arguments.dropFirst().joined(separator: " "),
    userInfo: nil, deliverImmediately: true)
RunLoop.current.run(until: Date().addingTimeInterval(0.1))
