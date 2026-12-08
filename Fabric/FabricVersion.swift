//
//  FabricVersion.swift
//  Fabric
//

/// Fabric's own version, the one saved documents record for the core nodes.
///
/// Swift packages carry no version at run time (it is a git tag chosen by the
/// depending app), and the host app's bundle version belongs to the app, not
/// Fabric. Update this when tagging a Fabric release.
public enum FabricVersion
{
    public static let current = "1.0.0"
}
