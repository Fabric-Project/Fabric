import Testing
import Satin
@testable import Fabric

/// Custom attribute names in settings follow Satin's one rule, and a settings view can say why a
/// name can't be used before any node fails on it.
@Suite("Points custom attribute names")
struct PointsCustomAttributeNameTests
{
    private let age = PointsCustomAttribute(name: "age", components: 1)

    @Test("A name that differs only by case from one listed is a duplicate")
    func caseInsensitiveDuplicate()
    {
        #expect(PointsCustomAttribute.problem(adding: "Age", to: [age], requiringIdentifiers: false)
                == AttributeNameError.duplicate(.custom("Age")).localizedDescription)
        #expect(PointsCustomAttribute.normalized([age, PointsCustomAttribute(name: "AGE", components: 2)], requiringIdentifiers: false) == [age])
    }

    @Test("A Metal reserved word is flagged with Satin's reason")
    func reservedWord()
    {
        #expect(PointsCustomAttribute.problem(adding: "float", to: [], requiringIdentifiers: false)
                == AttributeNameError.reservedWord("float").localizedDescription)
        #expect(!PointsCustomAttribute.isIdentifier("kernel"))
    }

    @Test("Kernel fields need shader identifiers; an empty or usable name has no problem")
    func identifiers()
    {
        #expect(PointsCustomAttribute.problem(adding: "my attr", to: [], requiringIdentifiers: true) != nil)
        #expect(PointsCustomAttribute.problem(adding: "my attr", to: [], requiringIdentifiers: false) == nil)
        #expect(PointsCustomAttribute.problem(adding: "  ", to: [age], requiringIdentifiers: true) == nil)
        #expect(PointsCustomAttribute.problem(adding: "heat", to: [age], requiringIdentifiers: true) == nil)
    }
}
