import Foundation
import LibreChatDomain

/// `GET /api/balance` and `GET /api/banner` from LibreChat dev.
public enum LibreChatBalanceAPI {
    /// The balance read. Nil means the server has no balance to show: 204
    /// when balances are off for this account, 404 when no record exists.
    public static func balance(from response: HTTPResponse) throws -> UserBalance? {
        switch response.statusCode {
        case 204, 404:
            return nil
        case 200..<300:
            break
        default:
            throw LibreChatProtocolError.httpStatus(response.statusCode, message: nil, retryAfter: nil)
        }
        let dto: BalanceDTO
        do {
            dto = try JSONDecoder().decode(BalanceDTO.self, from: response.data)
        } catch {
            throw LibreChatProtocolError.decoding(error.localizedDescription)
        }
        guard let credits = dto.tokenCredits, credits.isFinite else { return nil }
        return UserBalance(
            tokenCredits: credits,
            autoRefillEnabled: dto.autoRefillEnabled == true,
            refillIntervalValue: dto.refillIntervalValue,
            refillIntervalUnit: dto.refillIntervalUnit.flatMap(BalanceRefillUnit.init(rawValue:)),
            lastRefill: dto.lastRefill.flatMap(parseDate),
            refillAmount: dto.refillAmount,
            refillsByReset: dto.refillMode == "reset",
            refillAnchor: dto.refillAnchor,
            allotment: dto.allotment,
            allottedAt: dto.allottedAt.flatMap(parseDate)
        )
    }

    /// The banner read; the server answers `null` when none is active.
    public static func banner(from data: Data) throws -> ServerBanner? {
        guard !data.isEmpty else { return nil }
        let dto: BannerDTO?
        do {
            dto = try JSONDecoder().decode(BannerDTO?.self, from: data)
        } catch {
            throw LibreChatProtocolError.decoding(error.localizedDescription)
        }
        guard let dto, let message = dto.message,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ServerBanner(bannerId: dto.bannerId ?? "", message: message, persistable: dto.persistable == true)
    }

    static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

private struct BalanceDTO: Decodable {
    let tokenCredits: Double?
    let autoRefillEnabled: Bool?
    let refillIntervalValue: Double?
    let refillIntervalUnit: String?
    let lastRefill: String?
    let refillAmount: Double?
    let refillMode: String?
    let refillAnchor: String?
    let allotment: Double?
    let allottedAt: String?
}

private struct BannerDTO: Decodable {
    let bannerId: String?
    let message: String?
    let persistable: Bool?
}
