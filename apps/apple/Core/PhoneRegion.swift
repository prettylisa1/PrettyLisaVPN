import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public metadata only. Never share credentials, identifiers or destinations.
public struct PhoneRegion: Sendable {
    public let ip: String
    public let country: String?
    public let city: String?

    public static func lookup(using transport: any HTTPTransport = SecureHTTPTransport()) async -> Self? {
        for origin in ["https://ipwho.is/", "https://ipinfo.io/json"] {
            guard !Task.isCancelled, let url = URL(string: origin) else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, status) = try? await transport.send(request), status == 200, data.count <= 16384,
                  let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  fields["success"] as? Bool != false, let ip = fields["ip"] as? String,
                  ip.range(of: "^[0-9a-fA-F:.]{3,45}$", options: .regularExpression) != nil else { continue }
            let country = (fields["country_code"] ?? fields["country"]) as? String
            let city = fields["city"] as? String
            return Self(ip: ip, country: country.flatMap { $0.range(of: "^[A-Z]{2}$", options: .regularExpression) == nil ? nil : $0 },
                        city: city.flatMap { $0.isEmpty || $0.count > 80 || $0.contains(where: { $0.isNewline }) ? nil : $0 })
        }
        return nil
    }
}
