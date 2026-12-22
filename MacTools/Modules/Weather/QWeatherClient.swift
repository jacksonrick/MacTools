import Foundation

/// 和风天气的 REST 客户端。
///
/// 只做两件事：把 `地址 + 密钥 + 城市` 变成一次请求、把响应变成 `WeatherSnapshot`。
/// 不做重试、不做缓存、不持有状态 —— 那些归 `WeatherStore`，
/// 这样这个类型可以脱离 UI 和网络被单独断言。
struct QWeatherClient: Sendable {

    /// 控制台里给的 API Host。新账号是 xxx.re.qweatherapi.com，老账号可以填 devapi.qweather.com。
    /// 允许用户粘成 "https://xxx/" 的形式，进来先洗一遍。
    let host: String
    let key: String

    static var defaultHost: String { SettingsStore.defaultWeatherHost }

    init(host: String, key: String) {
        self.host = Self.normalize(host: host)
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 去掉用户可能一起粘进来的协议、路径和空白。
    static func normalize(host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where value.lowercased().hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        if let slash = value.firstIndex(where: { $0 == "/" }) {
            value = String(value[value.startIndex..<slash])
        }
        return value.isEmpty ? defaultHost : value
    }

    var isConfigured: Bool { !key.isEmpty && !host.isEmpty }

    // MARK: - 对外

    /// 实时天气 + 今日高低温。两个接口并行发，省一个往返。
    ///
    /// 高低温来自 3 天预报的第一天：实时接口只给当前温度，**今天的最高/最低必须另取**。
    /// 3 天预报失败时不让整次刷新失败 —— 温度是主角，高低温只是右下角那列小字。
    func snapshot(location: String) async throws -> WeatherSnapshot {
        async let now: NowResponse = get(path: "/v7/weather/now", location: location)
        let daily: DailyResponse? = try? await get(path: "/v7/weather/3d", location: location)
        let current = try await now
        let today = daily?.daily?.first
        return try makeSnapshot(
            from: current,
            highC: today.flatMap { Int($0.tempMax) },
            lowC: today.flatMap { Int($0.tempMin) }
        )
    }

    /// 天气窗口用：实时天气 + 未来 7 天逐日预报，一次并行发完。
    ///
    /// 7d 接口固定从今天开始返回 7 条，第一条就是今天，所以实时快照的今高低温
    /// 也直接用第一条，不再额外请求 3d。
    func report(location: String) async throws -> WeatherReport {
        async let now: NowResponse = get(path: "/v7/weather/now", location: location)
        async let weekly: DailyResponse = get(path: "/v7/weather/7d", location: location)
        let current = try await now
        let forecast = try await weekly

        let days = (forecast.daily ?? []).compactMap { day -> WeatherForecastDay? in
            guard let date = day.fxDate, !date.isEmpty,
                  let high = Int(day.tempMax), let low = Int(day.tempMin) else { return nil }
            return WeatherForecastDay(
                date: date,
                highC: high,
                lowC: low,
                iconCode: day.iconDay ?? "100",
                text: day.textDay ?? ""
            )
        }
        guard let today = days.first else {
            // 7d 返回空数组 / 字段结构不对：不能拿一张空表糊弄窗口。
            throw WeatherError.decoding
        }
        let snapshot = try makeSnapshot(from: current, highC: today.highC, lowC: today.lowC)
        return WeatherReport(snapshot: snapshot, days: days)
    }

    private func makeSnapshot(from current: NowResponse, highC: Int?, lowC: Int?) throws -> WeatherSnapshot {
        guard let payload = current.now, let temp = Int(payload.temp) else {
            // code 是 200 却拿不到 now：响应结构不对（多半是域名指错了）。
            throw current.code == "200" ? WeatherError.decoding : WeatherError.api(current.code)
        }
        return WeatherSnapshot(
            tempC: temp,
            feelsLikeC: payload.feelsLike.flatMap { Int($0) },
            text: payload.text,
            iconCode: payload.icon,
            highC: highC,
            lowC: lowC,
            humidity: payload.humidity.flatMap { Int($0) },
            updatedAt: Date()
        )
    }

    /// 城市名 → LocationID。输入"北京"返回 `101010100`。
    ///
    /// 存 ID 而不是每次带城市名：查询接口按 ID 命中率最高，而且中文名在 URL 里
    /// 还要过一遍百分号编码，多一个出错的地方。
    func lookup(city: String) async throws -> ResolvedCity {
        let response: GeoResponse = try await get(path: "/geo/v2/city/lookup", location: city)
        guard let first = response.location?.first else {
            throw WeatherError.api(response.code == "200" ? "404" : response.code)
        }
        // label 带上省份，重名城市（比如两个"朝阳"）在设置页里能分清；
        // name 是接口原样返回的纯城市名，网格右下角只放得下这个。
        let label = first.adm1.isEmpty || first.adm1 == first.name
            ? first.name
            : "\(first.adm1)·\(first.name)"
        return ResolvedCity(
            id: first.id,
            label: label,
            name: first.name,
            displayName: ResolvedCity.displayName(
                province: first.adm1,
                city: first.adm2,
                name: first.name
            )
        )
    }

    // MARK: - 传输

    private func get<T: Decodable>(path: String, location: String) async throws -> T {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = [
            URLQueryItem(name: "location", value: location),
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "lang", value: "zh"),
            URLQueryItem(name: "unit", value: "m"),
        ]
        guard let url = components.url else { throw WeatherError.badHost(host) }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        // 和风不校验 UA，但默认的 CFNetwork UA 在某些代理后面会被拦，显式给一个。
        request.setValue("MacTools/1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw WeatherError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            // 和风的业务错误码在 body 里，HTTP 状态基本恒为 200；走到这里说明是
            // 网关/域名层面的问题，最常见的就是 API 地址填错。
            throw WeatherError.http(http.statusCode)
        }
        do {
            let decoded = try JSONDecoder().decode(T.self, from: data)
            // 每个响应都有 code，统一在这里拦：成功是 "200"，其余都是业务错误。
            if let coded = decoded as? QWeatherCoded, coded.code != "200" {
                throw WeatherError.api(coded.code)
            }
            return decoded
        } catch let error as WeatherError {
            throw error
        } catch {
            throw WeatherError.decoding
        }
    }

    // MARK: - 响应

    private struct NowResponse: Decodable, QWeatherCoded {
        let code: String
        let now: Now?

        struct Now: Decodable {
            let temp: String
            let feelsLike: String?
            let text: String
            let icon: String
            let humidity: String?
        }
    }

    private struct DailyResponse: Decodable, QWeatherCoded {
        let code: String
        let daily: [Day]?

        struct Day: Decodable {
            let tempMax: String
            let tempMin: String
            let fxDate: String?
            let iconDay: String?
            let textDay: String?
        }
    }

    private struct GeoResponse: Decodable, QWeatherCoded {
        let code: String
        let location: [Place]?

        struct Place: Decodable {
            let name: String
            let id: String
            let adm1: String
            let adm2: String

            private enum CodingKeys: String, CodingKey {
                case name, id, adm1, adm2
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                name = (try? container.decode(String.self, forKey: .name)) ?? ""
                id = (try? container.decode(String.self, forKey: .id)) ?? ""
                adm1 = (try? container.decode(String.self, forKey: .adm1)) ?? ""
                adm2 = (try? container.decode(String.self, forKey: .adm2)) ?? ""
            }
        }
    }
}

/// 城市名解析结果。
///
/// 两个展示名各有各的用处：`label` 带省份（"北京市·北京"），设置页里用来区分同名城市；
/// `name` 是接口原样给的（"北京"），2×1 的格子右下角只放得下这个。
struct ResolvedCity: Sendable, Equatable {
    let id: String
    let label: String
    let name: String
    /// 省 + 市全称（"安徽省合肥市"），天气窗口标题用；直辖市不重复（"北京市"）。
    let displayName: String

    /// 直辖市 GeoAPI 的 adm1 / adm2 都是"北京市"，直接拼会变成"北京市北京市"。
    static func displayName(province: String, city: String, name: String) -> String {
        let provincePart = province.trimmingCharacters(in: .whitespacesAndNewlines)
        let cityPart = (city.isEmpty ? name : city).trimmingCharacters(in: .whitespacesAndNewlines)
        if provincePart.isEmpty { return cityPart.isEmpty ? name : cityPart }
        if cityPart.isEmpty { return provincePart }
        if cityPart == provincePart || cityPart.hasPrefix(provincePart) || provincePart.hasPrefix(cityPart) {
            return provincePart.count >= cityPart.count ? provincePart : cityPart
        }
        return provincePart + cityPart
    }
}

/// 和风所有响应都带一个字符串 `code`。
private protocol QWeatherCoded {
    var code: String { get }
}

enum WeatherError: LocalizedError, Equatable {
    case notConfigured
    case noCity
    case badHost(String)
    case http(Int)
    case api(String)
    case decoding
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "未填 API 地址或密钥"
        case .noCity: return "未设置城市"
        case .badHost(let host): return "API 地址不合法：\(host)"
        case .http(let code): return "请求失败（HTTP \(code)），请检查 API 地址"
        case .api(let code): return QWeatherCode.message(for: code)
        case .decoding: return "响应无法解析，请确认 API 地址指向和风天气"
        case .network(let message): return "网络错误：\(message)"
        }
    }
}
