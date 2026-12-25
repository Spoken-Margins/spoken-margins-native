import Foundation

/// Runs one XML parser callback and frees what Foundation autoreleased in it. `XMLParser.parse()` returns to no run
/// loop until the whole feed is read, so without this the strings and regular expression results of every episode stay
/// alive together: adding a 20 MB feed took about 1 GB (#6929).
func drainingEachElement(_ body: () -> Void) {
    #if canImport(ObjectiveC)
    autoreleasepool { body() }
    #else
    body()
    #endif
}
