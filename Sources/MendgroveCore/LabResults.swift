import Foundation

/// Metadata common to a numeric measurement and a qualitative observation.
/// Reference text is for nonnumeric results or notes such as "Not established".
public struct LabInfo:Codable,Hashable,Sendable {
    public var panel:String
    public var printedName:String?
    public var referenceText:String?
    public var calculated:Bool
    /// Only a method explicitly supplied by the source report.
    public var method:String?
    public init(_ panel:String,printedName:String? = nil,referenceText:String? = nil,calculated:Bool = false,method:String? = nil) {
        self.panel = panel.trim.or("Lab results")
        self.printedName = printedName?.trim
        self.referenceText = referenceText?.trim
        self.calculated = calculated
        self.method = method?.trim
    }
}
