import Foundation

/// What sort of machine it is, for its picture and its group.
nonisolated enum MachineKind: Equatable {
    enum Pi: Equatable { case standard, zero, keyboard }

    case mac, raspberryPi(Pi), board, laptop, tablet, handheld, mini, desktop, server, nas, virtual, container

    /// Shown beside the model, when the model doesn't say so itself.
    var label: String? {
        switch self {
        case .mac, .raspberryPi: nil
        case .board: "Single-board computer"
        case .laptop: "Laptop"
        case .tablet: "Tablet"
        case .handheld: "Handheld"
        case .mini: "Mini PC"
        case .desktop: "Desktop"
        case .server: "Server"
        case .nas: "NAS"
        case .virtual: "Virtual machine"
        case .container: "Container"
        }
    }
}

nonisolated extension HostInfo {
    var kind: MachineKind {
        if isMac { return .mac }
        let model = model.lowercased()
        if model.contains("raspberry pi") {
            if model.contains("zero") { return .raspberryPi(.zero) }
            return .raspberryPi(model.contains("pi 400") || model.contains("pi 500") ? .keyboard : .standard)
        }
        func mentions(_ words: String...) -> Bool { words.contains { model.contains($0) } }
        // Agents before 1.7 don't say, but virtual hardware names itself.
        if mentions("virtual machine", "vmware", "virtualbox", "qemu", "kvm", "parallels", "bochs", "openstack", "droplet",
                    "google compute engine", "amazon ec2", "hvm domu", "xen", "hetzner vserver", "apple virtualization") { return .virtual }
        if mentions("steam deck", "jupiter", "galileo", "rog ally", "legion go") { return .handheld }
        if mentions("synology", "qnap", "truenas", "ugreen", "asustor", "terramaster") { return .nas }
        if mentions("jetson", "orange pi", "banana pi", "odroid", "radxa", "rock pi", "rock 5", "beaglebone", "pine64", "libre computer", "nanopi") { return .board }
        switch form {
        case "laptop": return .laptop
        case "tablet": return .tablet
        case "handheld": return .handheld
        case "mini": return .mini
        case "desktop": return .desktop
        case "server": return .server
        case "nas": return .nas
        case "vm": return .virtual
        case "container": return .container
        case "board": return .board
        default: break
        }
        if isPortable { return .laptop }
        if mentions("minisforum", "micro computer(hk)", "beelink", "azw", "nuc", "geekom", "gmktec", "optiplex micro") { return .mini }
        return isWindows ? .desktop : .server
    }

    /// The model without the legal small print: "Minisforum NAB6", not
    /// "Micro Computer(HK) Tech Limited NAB6".
    var modelName: String {
        var name = model.range(of: " Rev ").map { String(model[..<$0.lowerBound]) } ?? model
        for (official, short) in Self.makers where name.lowercased().hasPrefix(official.lowercased()) {
            let rest = name.dropFirst(official.count).trimmingCharacters(in: .whitespaces)
            name = rest.lowercased().hasPrefix(short.lowercased()) ? rest : "\(short) \(rest)"
            break
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    private static let makers: [(String, String)] = [
        ("Micro Computer(HK) Tech Limited", "Minisforum"), ("Micro Computer (HK) Tech Limited", "Minisforum"),
        ("AZW", "Beelink"), ("Dell Inc.", "Dell"), ("LENOVO", "Lenovo"), ("Hewlett-Packard", "HP"),
        ("ASUSTeK COMPUTER INC.", "ASUS"), ("Micro-Star International Co., Ltd.", "MSI"), ("Micro-Star International Co., Ltd", "MSI"),
        ("Gigabyte Technology Co., Ltd.", "Gigabyte"), ("Intel(R) Client Systems", "Intel"), ("Intel Corporation", "Intel"),
        ("Microsoft Corporation", "Microsoft"), ("Acer, Inc.", "Acer"), ("SAMSUNG ELECTRONICS CO., LTD.", "Samsung"),
        ("Synology Inc.", "Synology"), ("GMKtec", "GMKtec"), ("Valve", "Valve"),
    ]

    /// Model and type, leaving out what's already said elsewhere.
    var modelDetail: String {
        let name = modelName == hardwareName ? nil : modelName
        let label = kind.label.flatMap { (name ?? "").localizedCaseInsensitiveContains($0) ? nil : $0 }
        return [name, label].compactMap { $0 }.joined(separator: " · ")
    }
}
