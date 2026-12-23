import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object(StudioSettings)

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let result = try? value.decode(Bool.self) { self = .bool(result) }
        else if let result = try? value.decode(Double.self) { self = .number(result) }
        else if let result = try? value.decode(String.self) { self = .string(result) }
        else if let result = try? value.decode([JSONValue].self) { self = .array(result) }
        else { self = .object(try value.decode(StudioSettings.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let item): try value.encode(item)
        case .number(let item): try value.encode(item)
        case .string(let item): try value.encode(item)
        case .array(let item): try value.encode(item)
        case .object(let item): try value.encode(item)
        }
    }

    public var text: String? { if case .string(let value) = self { value } else { nil } }
    public var flag: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
    public var fields: StudioSettings? { if case .object(let value) = self { value } else { nil } }

    public static func strings(_ values: [String]) -> Self { .array(values.map(Self.string)) }
}

public typealias StudioSettings = [String: JSONValue]

public struct StudioAPI: Decodable, Sendable {
    public let url: URL
    private let token: String

    public enum Failure: LocalizedError {
        case request(String)
        public var errorDescription: String? {
            switch self { case .request(let message): message }
        }
    }

    public func request<Response: Decodable>(
        _ path: String, _ body: StudioSettings? = nil, as: Response.Type = Response.self
    ) async throws -> Response {
        try JSONDecoder().decode(Response.self, from: await data(path, body))
    }

    /// The service's answer as it came.
    public func data(_ path: String, _ body: StudioSettings? = nil) async throws -> Data {
        var request = URLRequest(url: url.appendingPathComponent(path))
        request.timeoutInterval = 180
        request.setValue(token, forHTTPHeaderField: "X-Protoke-Token")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(StudioSettings.self, from: data))?["error"]?.text
            throw Failure.request(message ?? "The studio service could not complete the request.")
        }
        return data
    }

    public func media(_ job: String, _ track: Int, _ kind: String, version: String? = nil) -> URL {
        let base = url.appendingPathComponent("api/studio/\(job)/\(track)/\(kind)")
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "token", value: token)]
        if let version { parts.queryItems?.append(URLQueryItem(name: "version", value: version)) }
        return parts.url ?? base
    }
}
