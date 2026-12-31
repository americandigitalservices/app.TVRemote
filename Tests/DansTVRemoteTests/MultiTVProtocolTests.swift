import XCTest
import CryptoKit
import Network
@testable import DansTVRemote

final class MultiTVProtocolTests: XCTestCase {

    // MARK: - Samsung Tizen

    func testSamsungDeviceInfoJSONParsing() {
        let json = """
        {
          "device": {
            "OS": "Tizen",
            "PowerState": "on",
            "TokenAuthSupport": "true",
            "id": "uuid:11111111-2222-3333-4444-555555555555",
            "ip": "192.168.1.60",
            "modelName": "QN43Q60BAFXZA",
            "name": "Bedroom TV",
            "type": "Samsung SmartTV",
            "wifiMac": "AA:BB:CC:DD:EE:01"
          },
          "id": "uuid:11111111-2222-3333-4444-555555555555",
          "name": "Bedroom TV",
          "type": "Samsung SmartTV"
        }
        """
        let info = SamsungDeviceInfo.parseDeviceInfoJSON(Data(json.utf8))
        XCTAssertEqual(info?.id, "uuid:11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(info?.name, "Bedroom TV")
        XCTAssertEqual(info?.modelName, "QN43Q60BAFXZA")
        XCTAssertEqual(info?.os, "Tizen")
        XCTAssertEqual(info?.wifiMac, "AA:BB:CC:DD:EE:01")
        XCTAssertEqual(info?.tokenAuthSupport, true)

        // Non-Samsung payload should return nil
        XCTAssertNil(SamsungDeviceInfo.parseDeviceInfoJSON(Data("{\"type\":\"Router\"}".utf8)))
    }

    func testSamsungKeyPayloadAndWakeOnLANPacket() throws {
        let payload = SamsungTVClient.makeKeyPayload(key: "KEY_VOLUP")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        XCTAssertEqual(obj["method"] as? String, "ms.remote.control")
        let params = try XCTUnwrap(obj["params"] as? [String: Any])
        XCTAssertEqual(params["DataOfCmd"] as? String, "KEY_VOLUP")
        XCTAssertEqual(params["Cmd"] as? String, "Click")

        XCTAssertEqual(SamsungTVClient.mapCommandToKey("input_source"), "KEY_SOURCE")
        XCTAssertEqual(SamsungTVClient.mapCommandToKey("menu"), "KEY_RETURN")
        XCTAssertEqual(SamsungTVClient.mapCommandToKey("hdmi1"), "KEY_HDMI1")
        XCTAssertEqual(SamsungTVClient.mapCommandToKey("num_5"), "KEY_5")
        XCTAssertEqual(SamsungTVClient.mapCommandToKey("color_red"), "KEY_RED")
        XCTAssertEqual(SamsungTVClient.mapCommandToKey("channel_prev"), "KEY_PRECH")
        XCTAssertEqual(SamsungTVClient.mapCommandToKey("settings_menu"), "KEY_MENU")

        // Wake-on-LAN 102-byte magic packet
        let wol = try XCTUnwrap(SamsungTVClient.buildWakeOnLANPacket(macAddress: "AA:BB:CC:DD:EE:01"))
        XCTAssertEqual(wol.count, 102)
        XCTAssertEqual(Data(wol.prefix(6)), Data(repeating: 0xFF, count: 6))
        let expectedMac = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0x01])
        for i in 0..<16 {
            let offset = 6 + i * 6
            XCTAssertEqual(Data(wol[offset..<(offset + 6)]), expectedMac)
        }
        XCTAssertNil(SamsungTVClient.buildWakeOnLANPacket(macAddress: "not-a-mac"))

        // Installed apps parsing (with app_type for DEEP_LINK vs NATIVE_LAUNCH) & alternate Tizen IDs
        let installedDict: [String: Any] = [
            "event": "ed.installedApp.get",
            "data": [
                "data": [
                    ["appId": "111299001912", "name": "YouTube", "app_type": 2],
                    ["appId": "11101200001", "name": "Netflix", "app_type": 4],
                ]
            ]
        ]
        let parsedApps = SamsungTVClient.parseInstalledAppsWithTypes(installedDict)
        XCTAssertEqual(parsedApps.apps.map(\.name), ["Netflix", "YouTube"])
        XCTAssertEqual(parsedApps.appTypes["111299001912"], 2)
        XCTAssertEqual(parsedApps.appTypes["11101200001"], 4)
        XCTAssertEqual(SamsungTVClient.actionType(forAppType: 2), "DEEP_LINK")
        XCTAssertEqual(SamsungTVClient.actionType(forAppType: 4), "NATIVE_LAUNCH")
        XCTAssertTrue(SamsungTVClient.candidateAppIds(for: "3201907018807").contains("11101200001"))
        XCTAssertTrue(SamsungTVClient.candidateAppIds(for: "111299001912").contains("9Ur5IzDKqV.TizenYouTube"))
        let nativeLaunch = SamsungTVClient.makeLaunchPayload(appId: "11101200001", actionType: "NATIVE_LAUNCH")
        XCTAssertTrue(nativeLaunch.contains("\"action_type\":\"NATIVE_LAUNCH\""))
    }

    func testSamsungLegacyHJSeriesDetectionCryptoAndCommandFraming() throws {
        // Real 2014 Samsung UN50H6350 H-series /api/v2/ response
        let legacyJSON = """
        {
          "id": "22222222-3333-4444-5555-aabbccddee02",
          "name": "Living Room Samsung TV",
          "version": "2.0.24",
          "device": {
            "type": "Samsung SmartTV",
            "duid": "22222222-3333-4444-5555-aabbccddee02",
            "model": "14_X14_2D",
            "modelName": "UN50H6350",
            "description": "Samsung TV RCR",
            "networkType": "wired",
            "ip": "192.168.1.65",
            "name": "Living Room Samsung TV",
            "id": "22222222-3333-4444-5555-aabbccddee02",
            "msfVersion": "2.0.24"
          },
          "type": "Samsung SmartTV"
        }
        """
        let info = try XCTUnwrap(SamsungDeviceInfo.parseDeviceInfoJSON(Data(legacyJSON.utf8)))
        XCTAssertTrue(info.isLegacyEncrypted)
        XCTAssertFalse(info.tokenAuthSupport)
        XCTAssertEqual(info.modelName, "UN50H6350")
        XCTAssertEqual(info.os, "Orsay (SmartView)")
        XCTAssertEqual(info.wifiMac, "aa:bb:cc:dd:ee:02")

        // Verify ServerHello structure & length
        let hello = try XCTUnwrap(SamsungSmartCrypto.generateServerHello(userId: "654321", pin: "1234"))
        XCTAssertEqual(hello.aesKey.count, 16)
        XCTAssertEqual(hello.dataHash.count, 20)
        // 7-byte header + 4-byte payloadLen + 4-byte userIdLen + 6-byte userId + 128-byte swapped + 5-byte trailer = 154 bytes
        XCTAssertEqual(hello.serverHello.count, 154)
        XCTAssertEqual(Data(hello.serverHello.prefix(2)), Data([0x01, 0x02]))

        // Verify Ack generation & verification
        let skPrime = SamsungSmartCrypto.sha1(Data("test-session".utf8))
        let serverAck = SamsungSmartCrypto.generateServerAcknowledge(skPrime: skPrime)
        XCTAssertTrue(serverAck.hasPrefix("0103000000000000000014"))
        XCTAssertTrue(serverAck.hasSuffix("0000000000"))

        var clientAckSeed = skPrime
        clientAckSeed.append(0x02)
        let validClientAck = "0104000000000000000014" + SamsungSmartCrypto.dataToHexUpper(SamsungSmartCrypto.sha1(clientAckSeed)) + "0000000000"
        XCTAssertTrue(SamsungSmartCrypto.verifyClientAcknowledge(validClientAck, skPrime: skPrime))
        XCTAssertFalse(SamsungSmartCrypto.verifyClientAcknowledge(serverAck, skPrime: skPrime))

        // Verify Socket.IO encrypted command frame round-trips cleanly
        let ctxKey = Data((0..<16).map { UInt8($0 + 1) })
        let frame = try XCTUnwrap(SamsungSmartCrypto.buildEncryptedCommandFrame(keyCommand: "KEY_VOLUP", sessionId: 3, ctxKey: ctxKey))
        XCTAssertTrue(frame.hasPrefix("5::/com.samsung.companion:"))
        XCTAssertTrue(frame.contains("\"Session_Id\":3"))

        // Verify 10-round AES-128 matches CommonCrypto & 3-round key transform migrates legacy tokens
        let transKey = try XCTUnwrap(SamsungSmartCrypto.hexToData(SamsungSmartCrypto.transKeyHex))
        let sampleBlock = Data((0..<16).map { UInt8($0) })
        let cc10 = try XCTUnwrap(SamsungSmartCrypto.aesCrypt(operation: 0, options: 2, key: transKey, input: sampleBlock))
        let sw10 = try XCTUnwrap(SamsungSmartCrypto.aes128EncryptBlock(sampleBlock, key16: transKey, rounds: 10))
        XCTAssertEqual(sw10, cc10)

        let expected3 = try XCTUnwrap(SamsungSmartCrypto.applyKeyTransform(sampleBlock))
        XCTAssertNotEqual(expected3, cc10)
        let legacyMigrated = try XCTUnwrap(SamsungEncryptedClient.decodeStoredCredential("hj:2:\(SamsungSmartCrypto.dataToHexUpper(cc10))"))
        XCTAssertEqual(legacyMigrated.sessionId, 2)
        XCTAssertEqual(legacyMigrated.ctxKey, expected3)

        // Verify stored credential encoding/decoding & step response parsers
        let encoded = SamsungEncryptedClient.encodeStoredCredential(sessionId: 7, ctxKey: ctxKey)
        XCTAssertTrue(encoded.hasPrefix("hj3:"))
        let decoded = try XCTUnwrap(SamsungEncryptedClient.decodeStoredCredential(encoded))
        XCTAssertEqual(decoded.sessionId, 7)
        XCTAssertEqual(decoded.ctxKey, ctxKey)
        XCTAssertNil(SamsungEncryptedClient.decodeStoredCredential("approved"))

        let step1 = try XCTUnwrap(SamsungEncryptedClient.parseStep1Response("{\"auth_data\":\"{\\\"request_id\\\":\\\"0\\\",\\\"GeneratorClientHello\\\":\\\"0102ABCDEF\\\"}\"}"))
        XCTAssertEqual(step1.requestId, "0")
        XCTAssertEqual(step1.clientHelloHex, "0102ABCDEF")

        let step2 = try XCTUnwrap(SamsungEncryptedClient.parseStep2Response("{\"auth_data\":\"{\\\"ClientAckMsg\\\":\\\"0104FEED\\\",\\\"session_id\\\":2}\"}"))
        XCTAssertEqual(step2.clientAckHex, "0104FEED")
        XCTAssertEqual(step2.sessionId, 2)
    }

    // MARK: - Roku ECP

    func testRokuXMLParsingAndLiteralEncoding() throws {
        let deviceXML = """
        <device-info>
          <udn>29580000-0000-0000-0000-123456789abc</udn>
          <vendor-name>Roku</vendor-name>
          <model-name>Roku Ultra</model-name>
          <user-device-name>Living Room Roku</user-device-name>
          <software-version>16.0.4</software-version>
          <ecp-setting-mode>limited</ecp-setting-mode>
          <is-tv>false</is-tv>
        </device-info>
        """
        let dev = try XCTUnwrap(RokuTVClient.parseDeviceInfoXML(Data(deviceXML.utf8)))
        XCTAssertEqual(dev.id, "29580000-0000-0000-0000-123456789abc")
        XCTAssertEqual(dev.name, "Living Room Roku")
        XCTAssertEqual(dev.modelName, "Roku Ultra")
        XCTAssertEqual(dev.softwareVersion, "Roku OS 16.0.4")
        XCTAssertEqual(dev.ecpMode, "limited")
        XCTAssertFalse(dev.isTV)

        let appsXML = """
        <apps>
          <app id="12" type="appl" version="5.1">Netflix</app>
          <app id="837" type="appl" version="2.2">YouTube</app>
        </apps>
        """
        let apps = RokuTVClient.parseAppsXML(Data(appsXML.utf8), host: "192.168.1.68", port: 8060)
        XCTAssertEqual(apps.count, 2)
        XCTAssertEqual(apps[0].id, "12")
        XCTAssertEqual(apps[0].name, "Netflix")
        XCTAssertEqual(apps[0].iconURL, "http://192.168.1.68:8060/query/icon/12")

        let playerXML = """
        <player error="false" state="play">
          <plugin bandwidth="4400000 bps" id="12" name="Netflix"/>
          <position>125000 ms</position>
          <duration>3600000 ms</duration>
        </player>
        """
        let state = RokuTVClient.parseMediaPlayerXML(Data(playerXML.utf8))
        XCTAssertEqual(state.state, "play")
        XCTAssertEqual(state.pluginId, "12")
        XCTAssertEqual(state.pluginName, "Netflix")
        XCTAssertEqual(state.positionSec, 125)
        XCTAssertEqual(state.durationSec, 3600)

        XCTAssertEqual(RokuTVClient.encodeLiteralKey("a"), "Lit_a")
        XCTAssertEqual(RokuTVClient.encodeLiteralKey(" "), "Lit_%20")
        XCTAssertEqual(RokuTVClient.encodeLiteralKey("/"), "Lit_%2F")
    }

    func testRokuECP2ChallengeResponseAndPayloads() throws {
        // Verify exact Roku ECP-2 key transformation & SHA-1 challenge response
        let transformed = RokuTVClient.ecp2TransformKey()
        XCTAssertEqual(transformed, "F3A278B8-1C6F-44A9-9D89-F1979CA4C6F1")

        let challenge = "dGVzdC1jaGFsbGVuZ2U="
        let expectedDigest = Data(Insecure.SHA1.hash(data: Data((challenge + transformed).utf8))).base64EncodedString()
        XCTAssertEqual(RokuTVClient.ecp2AuthResponse(forChallenge: challenge), expectedDigest)

        // Verify key-press & launch ECP-2 JSON frames
        let keyJSON = try XCTUnwrap(RokuTVClient.ecp2CommandJSON(
            request: "key-press",
            requestId: "1",
            parameters: ["param-key": "Home"]
        ))
        let keyObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(keyJSON.utf8)) as? [String: String])
        XCTAssertEqual(keyObj["request"], "key-press")
        XCTAssertEqual(keyObj["request-id"], "1")
        XCTAssertEqual(keyObj["param-key"], "Home")

        let launchJSON = try XCTUnwrap(RokuTVClient.ecp2CommandJSON(
            request: "launch",
            requestId: "2",
            parameters: ["param-channel-id": "12"]
        ))
        let launchObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(launchJSON.utf8)) as? [String: String])
        XCTAssertEqual(launchObj["request"], "launch")
        XCTAssertEqual(launchObj["param-channel-id"], "12")

        // Verify ECP-2 incoming message parser handles mixed types cleanly
        let parsedChallenge = RokuTVClient.parseECP2Message(
            "{\"notify\":\"authenticate\",\"param-challenge\":\"abc123\",\"param-methods\":[\"client-id\"],\"timestamp\":\"12345\"}"
        )
        XCTAssertEqual(parsedChallenge["notify"], "authenticate")
        XCTAssertEqual(parsedChallenge["param-challenge"], "abc123")

        let parsedOK = RokuTVClient.parseECP2Message(
            "{\"response\":\"authenticate\",\"response-id\":\"0\",\"status\":\"200\",\"status-msg\":\"OK\"}"
        )
        XCTAssertEqual(parsedOK["response"], "authenticate")
        XCTAssertEqual(parsedOK["status"], "200")
    }

    func testRokuECP2WebSocketLoopbackHandshakeAndCommands() async throws {
        final class MockCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var headers = ""
            private var requests: [[String: String]] = []
            private var resumed = false

            func setHeaders(_ text: String) {
                lock.withLock { headers = text }
            }
            func appendRequest(_ msg: [String: String]) {
                lock.withLock { requests.append(msg) }
            }
            func claimResume() -> Bool {
                lock.withLock {
                    guard !resumed else { return false }
                    resumed = true
                    return true
                }
            }
            func snapshot() -> (String, [[String: String]]) {
                lock.withLock { (headers, requests) }
            }
        }

        let challenge = "bG9vcGJhY2stY2hhbGxlbmdl"
        let expectedResponse = RokuTVClient.ecp2AuthResponse(forChallenge: challenge)
        let queue = DispatchQueue(label: "com.danstvremote.test.roku-ecp2-mock")

        let listener = try NWListener(using: .tcp, on: .any)
        let capture = MockCapture()

        func sendWSFrame(_ text: String, on conn: NWConnection) {
            let payload = Data(text.utf8)
            var frame = Data([0x81])
            if payload.count < 126 {
                frame.append(UInt8(payload.count))
            } else {
                frame.append(126)
                frame.append(UInt8((payload.count >> 8) & 0xFF))
                frame.append(UInt8(payload.count & 0xFF))
            }
            frame.append(payload)
            conn.send(content: frame, completion: .idempotent)
        }

        func readWSFrames(on conn: NWConnection, buffer: [UInt8] = []) {
            conn.receive(minimumIncompleteLength: 2, maximumLength: 4096) { data, _, isComplete, error in
                guard error == nil, let data, !data.isEmpty else { return }
                var buf = buffer
                buf.append(contentsOf: data)
                while buf.count >= 2 {
                    let opcode = buf[0] & 0x0F
                    let masked = (buf[1] & 0x80) != 0
                    var len = Int(buf[1] & 0x7F)
                    var offset = 2
                    if len == 126 {
                        guard buf.count >= 4 else { break }
                        len = (Int(buf[2]) << 8) | Int(buf[3])
                        offset = 4
                    }
                    let maskLen = masked ? 4 : 0
                    guard buf.count >= offset + maskLen + len else { break }
                    var payload = Array(buf[(offset + maskLen)..<(offset + maskLen + len)])
                    if masked {
                        let mask = Array(buf[offset..<(offset + 4)])
                        for i in 0..<payload.count {
                            payload[i] ^= mask[i % 4]
                        }
                    }
                    buf.removeFirst(offset + maskLen + len)
                    if opcode == 0x8 { return } // close
                    if opcode == 0x1, let text = String(bytes: payload, encoding: .utf8) {
                        let msg = RokuTVClient.parseECP2Message(text)
                        capture.appendRequest(msg)
                        let reqName = msg["request"] ?? ""
                        let reqId = msg["request-id"] ?? "0"
                        if reqName == "authenticate" {
                            let ok = (msg["param-response"] == expectedResponse)
                            let status = ok ? "200" : "401"
                            sendWSFrame("{\"response\":\"authenticate\",\"response-id\":\"\(reqId)\",\"status\":\"\(status)\",\"status-msg\":\"OK\"}", on: conn)
                        } else {
                            sendWSFrame("{\"response\":\"\(reqName)\",\"response-id\":\"\(reqId)\",\"status\":\"200\",\"status-msg\":\"OK\"}", on: conn)
                        }
                    }
                }
                if !isComplete {
                    readWSFrames(on: conn, buffer: buf)
                }
            }
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue, capture.claimResume() {
                        cont.resume(returning: p)
                    }
                case .failed(let err):
                    if capture.claimResume() {
                        cont.resume(throwing: err)
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { conn in
                conn.start(queue: queue)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    guard let data, let reqText = String(data: data, encoding: .utf8) else { return }
                    capture.setHeaders(reqText)

                    var wsKey = ""
                    for line in reqText.components(separatedBy: "\r\n") {
                        if line.lowercased().hasPrefix("sec-websocket-key:") {
                            wsKey = line.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces)
                        }
                    }
                    let acceptSeed = wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
                    let accept = Data(Insecure.SHA1.hash(data: Data(acceptSeed.utf8))).base64EncodedString()
                    let upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\nSec-WebSocket-Protocol: ecp-2\r\n\r\n"
                    conn.send(content: Data(upgrade.utf8), completion: .contentProcessed { _ in
                        sendWSFrame("{\"notify\":\"authenticate\",\"param-challenge\":\"\(challenge)\"}", on: conn)
                        readWSFrames(on: conn)
                    })
                }
            }
            listener.start(queue: queue)
        }
        defer { listener.cancel() }

        let client = RokuTVClient(host: "127.0.0.1", port: port)
        try await client.connect()
        try await client.sendCommand("home")
        try await client.launchApp(appId: "12")
        await client.disconnect()

        let (headersSnapshot, requestsSnapshot) = capture.snapshot()

        XCTAssertTrue(headersSnapshot.lowercased().contains("sec-websocket-protocol: ecp-2"), "URLSessionWebSocketTask must send Sec-WebSocket-Protocol: ecp-2")
        XCTAssertTrue(headersSnapshot.lowercased().contains("origin: android"), "URLSessionWebSocketTask must send Origin: Android")
        XCTAssertEqual(requestsSnapshot.count, 3)
        XCTAssertEqual(requestsSnapshot[0]["request"], "authenticate")
        XCTAssertEqual(requestsSnapshot[0]["param-response"], expectedResponse)
        XCTAssertEqual(requestsSnapshot[1]["request"], "key-press")
        XCTAssertEqual(requestsSnapshot[1]["param-key"], "Home")
        XCTAssertEqual(requestsSnapshot[2]["request"], "launch")
        XCTAssertEqual(requestsSnapshot[2]["param-channel-id"], "12")
    }

    // MARK: - Fire TV & ADB

    func testADBProbeRejectsNonADBServiceAndAcceptsValidADBHandshake() async throws {
        // Pure 24-byte ADB header validation
        let authPkt = ADBPacket(command: ADBCommand.auth.rawValue, arg0: 1, arg1: 0, payload: Data(repeating: 0xAA, count: 20))
        let cnxnPkt = ADBPacket(command: ADBCommand.cnxn.rawValue, arg0: 0x0100_0000, arg1: 262_144, payload: Data("device::model=FireTV\0".utf8))
        let okayPkt = ADBPacket(command: ADBCommand.okay.rawValue, arg0: 1, arg1: 1, payload: Data())

        XCTAssertTrue(ADBClient.isValidADBProbeResponse(authPkt.serialize()))
        XCTAssertTrue(ADBClient.isValidADBProbeResponse(cnxnPkt.serialize()))
        XCTAssertFalse(ADBClient.isValidADBProbeResponse(okayPkt.serialize()))
        XCTAssertFalse(ADBClient.isValidADBProbeResponse(Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8)))
        XCTAssertFalse(ADBClient.isValidADBProbeResponse(Data(repeating: 0x90, count: 32))) // VISCA / PTZ camera bytes
        XCTAssertFalse(ADBClient.isValidADBProbeResponse(Data(repeating: 0x00, count: 12)))

        // Helper to spin up a loopback mock server on 127.0.0.1
        func startMockServer(reply: Data?) async throws -> (NWListener, UInt16) {
            final class ResumeFlag: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func claim() -> Bool {
                    lock.withLock {
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                }
            }
            let queue = DispatchQueue(label: "com.danstvremote.test.adb-probe.\(UUID().uuidString)")
            let listener = try NWListener(using: .tcp, on: .any)
            let flag = ResumeFlag()
            let port: UInt16 = try await withCheckedThrowingContinuation { cont in
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if let p = listener.port?.rawValue, flag.claim() {
                            cont.resume(returning: p)
                        }
                    case .failed(let err):
                        if flag.claim() { cont.resume(throwing: err) }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { conn in
                    conn.start(queue: queue)
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { _, _, _, _ in
                        if let reply {
                            conn.send(content: reply, completion: .contentProcessed { _ in
                                conn.cancel()
                            })
                        }
                    }
                }
                listener.start(queue: queue)
            }
            return (listener, port)
        }

        // 1. Non-ADB device on port 5555 (e.g. PTZ camera replying with non-ADB bytes) -> rejected
        let (cameraServer, cameraPort) = try await startMockServer(reply: Data("RTSP/1.0 400 Bad Request\r\n\r\n".utf8))
        defer { cameraServer.cancel() }
        let cameraMatched = await ADBClient.probePort(host: "127.0.0.1", port: cameraPort, timeoutSeconds: 0.8)
        XCTAssertFalse(cameraMatched)

        // 2. Silent non-ADB TCP listener on port 5555 -> rejected on timeout
        let (silentServer, silentPort) = try await startMockServer(reply: nil)
        defer { silentServer.cancel() }
        let silentMatched = await ADBClient.probePort(host: "127.0.0.1", port: silentPort, timeoutSeconds: 0.4)
        XCTAssertFalse(silentMatched)

        // 3. Genuine ADB daemon replying with AUTH token packet -> accepted
        let (adbServer, adbPort) = try await startMockServer(reply: authPkt.serialize())
        defer { adbServer.cancel() }
        let adbMatched = await ADBClient.probePort(host: "127.0.0.1", port: adbPort, timeoutSeconds: 0.8)
        XCTAssertTrue(adbMatched)
    }

    func testADBPacketFramingAndRSAKeyGeneration() async throws {
        let payload = Data("host::DansTVRemote\0".utf8)
        let pkt = ADBPacket(command: ADBCommand.cnxn.rawValue, arg0: 0x0100_0000, arg1: 262_144, payload: payload)
        let wire = pkt.serialize()
        XCTAssertEqual(wire.count, 24 + payload.count)

        let header = try XCTUnwrap(ADBPacket.parseHeader(wire))
        XCTAssertEqual(header.command, ADBCommand.cnxn.rawValue)
        XCTAssertEqual(header.arg0, 0x0100_0000)
        XCTAssertEqual(header.arg1, 262_144)
        XCTAssertEqual(Int(header.dataLen), payload.count)
        XCTAssertEqual(header.checksum, ADBPacket.checksum(payload))

        // Corrupt magic byte should fail header validation
        var corrupted = wire
        corrupted[23] ^= 0xFF
        XCTAssertNil(ADBPacket.parseHeader(corrupted))

        // Verify pure-Swift 2048-bit RSA ADB key creation, Android 524-byte pubkey encoding, and token signing off main thread
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DansTVRemoteADBTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (pubStr, sigLen, reloadedPubStr, perms) = try await Task.detached(priority: .userInitiated) {
            let keyPair = try ADBKeyPair.loadOrCreate(directory: tempDir)
            let token = Data((0..<20).map { UInt8($0 + 1) })
            let sig = try keyPair.signToken(token)
            let keyPath = tempDir.appendingPathComponent("adb_key.der").path
            let attrs = try FileManager.default.attributesOfItem(atPath: keyPath)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            let reloaded = try ADBKeyPair.loadOrCreate(directory: tempDir)
            return (keyPair.adbPublicKeyString, sig.count, reloaded.adbPublicKeyString, perms)
        }.value

        let parts = pubStr.split(separator: " ")
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(String(parts[1]), "DansTVRemote")
        let decodedPubStruct = try XCTUnwrap(Data(base64Encoded: String(parts[0])))
        XCTAssertEqual(decodedPubStruct.count, 524)
        XCTAssertEqual(sigLen, 256)
        XCTAssertEqual(perms, 0o600)
        XCTAssertEqual(reloadedPubStr, pubStr)
    }

    func testFireTVPackagesAndMediaSessionParsing() {
        let pmOut = """
        package:com.netflix.ninja
        package:com.amazon.avod
        package:com.plexapp.android
        package:com.example.customplayer
        """
        let apps = FireTVClient.parseInstalledPackages(pmOut)
        XCTAssertEqual(apps.map(\.name), ["Customplayer", "Netflix", "Plex", "Prime Video"])

        let dumpsys = """
        Sessions Stack - have 1 sessions:
          Netflix com.netflix.ninja/NetflixSession (userId=0)
            package=com.netflix.ninja
            active=true
            state=PlaybackState {state=3, position=245000, buffered position=0, speed=1.0}
            metadata: size=3, description=Stranger Things, Season 4, null
        """
        let np = FireTVClient.parseMediaSessionOutput(dumpsys)
        XCTAssertEqual(np.deviceState, "Playing")
        XCTAssertEqual(np.appId, "com.netflix.ninja")
        XCTAssertEqual(np.appName, "Netflix")
        XCTAssertEqual(np.title, "Stranger Things")
        XCTAssertEqual(np.artist, "Season 4")
        XCTAssertEqual(np.position, 245)

        XCTAssertEqual(FireTVClient.escapeForADBShellInputText("star wars \"iv\""), "star%swars%s\\\"iv\\\"")
    }

    func testFireTVEditionDIALParsingWakeupMACAndCommandRouting() throws {
        // OEM Fire TV Edition (e.g. Insignia/Toshiba on Fire OS 7) whose /dd.xml omits "Amazon" and "Fire TV"
        let insigniaDDXML = """
        <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>
          <deviceType>urn:schemas-upnp-org:device:tvdevice:1</deviceType>
          <friendlyName>Office TV</friendlyName>
          <manufacturer>INSIGNIA</manufacturer>
          <modelName>NS-43F301NA22</modelName>
          <UDN>uuid:00000000-1111-2222-3333-444444444444</UDN>
        </device></root>
        """
        let parsed = try XCTUnwrap(FireTVClient.parseDIALDescriptionXML(insigniaDDXML, host: "192.168.1.43"))
        XCTAssertEqual(parsed.id, "uuid:00000000-1111-2222-3333-444444444444")
        XCTAssertEqual(parsed.name, "Office TV")
        XCTAssertEqual(parsed.model, "INSIGNIA NS-43F301NA22")
        XCTAssertFalse(parsed.isExplicitAmazon)

        // Amazon-branded Fire TV Stick XML should set isExplicitAmazon = true
        let amazonXML = """
        <root><device><friendlyName>Den Stick</friendlyName><manufacturer>Amazon</manufacturer><modelName>AFTMM</modelName><UDN>uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee</UDN></device></root>
        """
        let parsedAmazon = try XCTUnwrap(FireTVClient.parseDIALDescriptionXML(amazonXML, host: "192.168.1.44"))
        XCTAssertTrue(parsedAmazon.isExplicitAmazon)
        XCTAssertEqual(parsedAmazon.model, "Amazon AFTMM")

        // DIAL /apps/FireTVRemote response confirms Fire TV even when state is dormant ("stopped")
        let dialRemoteXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <service xmlns="urn:dial-multiscreen-org:schemas:dial" dialVer="2.2.1">
          <name>FireTVRemote</name>
          <options allowStop="true"/>
          <state>stopped</state>
        </service>
        """
        XCTAssertTrue(FireTVClient.isFireTVRemoteDIALResponse(dialRemoteXML))
        XCTAssertFalse(FireTVClient.isFireTVRemoteDIALResponse("<service><name>Netflix</name><state>stopped</state></service>"))

        // SSDP WAKEUP header MAC extraction
        let ssdpPacket = """
        HTTP/1.1 200 OK\r
        LOCATION: http://192.168.1.43:60000/dd.xml\r
        ST: urn:dial-multiscreen-org:service:dial:1\r
        WAKEUP: MAC=AA:BB:CC:DD:EE:03;Timeout=20\r
        \r
        """
        XCTAssertEqual(FireTVClient.parseSSDPWakeupMAC(from: ssdpPacket), "aa:bb:cc:dd:ee:03")
        XCTAssertNil(FireTVClient.parseSSDPWakeupMAC(from: "HTTP/1.1 200 OK\r\nWAKEUP: MAC=invalid;Timeout=20\r\n"))

        // Native command routing (D-pad & EPG on /v1/FireTV, playback on /v1/media with /v1/FireTV fallback)
        XCTAssertEqual(FireTVClient.nativeCommandRoute(for: "up"), FireTVNativeRoute(path: "/v1/FireTV", action: "dpad_up", fallbackPath: nil))
        XCTAssertEqual(FireTVClient.nativeCommandRoute(for: "guide"), FireTVNativeRoute(path: "/v1/FireTV", action: "epg", fallbackPath: nil))
        XCTAssertEqual(FireTVClient.nativeCommandRoute(for: "play_pause"), FireTVNativeRoute(path: "/v1/media", action: "play", fallbackPath: "/v1/FireTV"))
        XCTAssertEqual(FireTVClient.nativeCommandRoute(for: "stop"), FireTVNativeRoute(path: "/v1/media", action: "pause", fallbackPath: "/v1/FireTV"))
        XCTAssertEqual(FireTVClient.nativeCommandRoute(for: "turn_off")?.action, "sleep")
        XCTAssertEqual(FireTVClient.nativeCommandRoute(for: "turn_on")?.action, "wakeup")

        // Media scan payload for Rewind ("back") and Fast Forward ("forward")
        let scanPayload = FireTVClient.makeMediaScanPayload(direction: "back", keyActionType: "keyDown")
        XCTAssertEqual(scanPayload["direction"] as? String, "back")
        let keyAction = try XCTUnwrap(scanPayload["keyAction"] as? [String: String])
        XCTAssertEqual(keyAction["keyActionType"], "keyDown")

        // Native /v1/FireTV/appsV2 parsing filters out uninstalled apps and retains real icons
        let appsV2JSON = """
        [
          {"appId":"com.netflix.ninja","name":"Netflix","isInstalled":true,"tvIconArt":"https://example.com/netflix.png"},
          {"appId":"com.sling","name":"Sling TV","isInstalled":false,"tvIconArt":"https://example.com/sling.png"},
          {"appId":"com.amazon.firetv.youtube","name":"YouTube","isInstalled":true,"iconArtSmallUri":"https://example.com/yt.png"}
        ]
        """
        let nativeApps = FireTVClient.parseNativeAppsJSON(Data(appsV2JSON.utf8))
        XCTAssertEqual(nativeApps.map(\.id), ["com.netflix.ninja", "com.amazon.firetv.youtube"])
        XCTAssertEqual(nativeApps[0].iconURL, "https://example.com/netflix.png")
        XCTAssertEqual(nativeApps[1].iconURL, "https://example.com/yt.png")

        // Fire TV capabilities: Wake-on-LAN when MAC is discovered; inputSource gated on ADB mode
        let fireWithMac = TVDevice(
            id: "uuid:fire-1",
            name: "Office Fire TV",
            address: "192.168.1.43",
            platform: .fireTV,
            model: "INSIGNIA NS-43F301NA22",
            os: "Fire OS",
            macAddress: "aa:bb:cc:dd:ee:03"
        )
        XCTAssertTrue(fireWithMac.capabilities.contains(.wakeOnLAN))
        XCTAssertTrue(fireWithMac.capabilities.contains(.extendedControls))
        XCTAssertFalse(fireWithMac.capabilities.contains(.inputSource))

        var fireADB = fireWithMac
        fireADB.fireTVUseADB = true
        XCTAssertTrue(fireADB.capabilities.contains(.inputSource))
        XCTAssertTrue(fireADB.capabilities.contains(.channelControls))

        let fireNoMac = TVDevice(
            id: "uuid:fire-2",
            name: "Stick",
            address: "192.168.1.44",
            platform: .fireTV,
            model: "Amazon AFTMM",
            os: "Fire OS"
        )
        XCTAssertFalse(fireNoMac.capabilities.contains(.wakeOnLAN))
    }

    // MARK: - Backwards-Compatible Credentials & Capabilities

    func testLegacyAppleTVCredentialsStillDecodeAndCapabilitiesAdapt() throws {
        let legacyJSON = """
        {
          "AA:BB:CC:DD:EE:FF": {
            "companion": {
              "ltpk": "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=",
              "ltsk": "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=",
              "atvId": "YXR2LWlk",
              "clientId": "Y2xpZW50LWlk"
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode([String: StoredDeviceCredentials].self, from: Data(legacyJSON.utf8))
        let creds = try XCTUnwrap(decoded["AA:BB:CC:DD:EE:FF"])
        XCTAssertNotNil(creds.companion)
        XCTAssertNil(creds.samsungToken)
        XCTAssertNil(creds.fireTVClientToken)

        let samsungDev = TVDevice(
            id: "uuid:sam",
            name: "Bedroom TV",
            address: "192.168.1.60",
            platform: .samsung,
            model: "QN43Q60BAFXZA",
            os: "Tizen",
            macAddress: "AA:BB:CC:DD:EE:01"
        )
        XCTAssertFalse(samsungDev.capabilities.contains(.nowPlaying))
        XCTAssertTrue(samsungDev.capabilities.contains(.inputSource))
        XCTAssertTrue(samsungDev.capabilities.contains(.wakeOnLAN))

        let rokuDev = TVDevice(id: "roku-1", name: "Roku", address: "192.168.1.68", platform: .roku, model: "Ultra", os: "Roku OS")
        XCTAssertTrue(rokuDev.paired)
        XCTAssertTrue(rokuDev.capabilities.contains(.nowPlaying))
        XCTAssertFalse(rokuDev.capabilities.contains(.scrubbing))
    }

    // MARK: - LG webOS

    func testLGWebOSSSDPRegisterPointerAndApps() throws {
        let ssdpXML = """
        <root>
          <device>
            <manufacturer>LG Electronics</manufacturer>
            <friendlyName>[LG] webOS TV OLED65C3</friendlyName>
            <modelName>OLED65C3PUA</modelName>
            <UDN>uuid:lg-12345678</UDN>
          </device>
        </root>
        """
        let info = try XCTUnwrap(LGTVClient.parseSSDPDescriptionXML(ssdpXML, host: "192.168.1.70"))
        XCTAssertEqual(info.id, "uuid:lg-12345678")
        XCTAssertEqual(info.name, "[LG] webOS TV OLED65C3")
        XCTAssertEqual(info.modelName, "OLED65C3PUA")

        let regJSON = LGTVClient.buildRegisterPayload(clientKey: "abc123key")
        let regObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(regJSON.utf8)) as? [String: Any])
        XCTAssertEqual(regObj["type"] as? String, "register")
        let regPayload = try XCTUnwrap(regObj["payload"] as? [String: Any])
        XCTAssertEqual(regPayload["client-key"] as? String, "abc123key")

        XCTAssertEqual(LGTVClient.makePointerButtonFrame(name: "UP"), "type:button\nname:UP\n\n")

        let lpPayload: [String: Any] = [
            "launchPoints": [
                ["id": "youtube.leanback.v4", "title": "YouTube", "icon": "http://192.168.1.70/yt.png"],
                ["id": "netflix", "title": "Netflix", "icon": "http://192.168.1.70/nf.png"],
            ]
        ]
        let apps = LGTVClient.parseLaunchPoints(lpPayload)
        XCTAssertEqual(apps.map(\.name), ["Netflix", "YouTube"])
        XCTAssertEqual(apps[0].iconURL, "http://192.168.1.70/nf.png")

        // Non-LG XML must never parse as LG
        XCTAssertNil(LGTVClient.parseSSDPDescriptionXML("<root><device><manufacturer>Samsung Electronics</manufacturer></device></root>", host: "192.168.1.65"))
    }

    func testUnreachableCachedHostNeverFabricatesFakeLGTVAndCachesRealMetadata() async throws {
        // Scanning an unreachable IP via explicitHosts must NOT produce a synthetic LG TV
        let fakeResults = await DeviceDiscovery.scan(knownHosts: [], explicitHosts: ["192.0.2.254"], timeoutSeconds: 0.4)
        XCTAssertTrue(fakeResults.isEmpty, "Unreachable IP must not be misidentified as LG TV")

        // Verify CredentialStore caches real TV metadata and only returns paired cached devices
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DansTVRemoteCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CredentialStore(directory: tempDir)
        let samsungCached = CachedTVDevice(
            deviceId: "22222222-3333-4444-5555-aabbccddee02",
            name: "Living Room Samsung TV",
            host: "192.168.1.65",
            platform: .samsung,
            model: "UN50H6350",
            os: "Orsay (SmartView)",
            companionPort: 0,
            airplayPort: 0,
            servicePort: 8000,
            macAddress: "aa:bb:cc:dd:ee:02",
            adbAvailable: false
        )
        store.rememberDevice(samsungCached)
        // Not paired yet -> should not appear in cachedPairedDevices
        XCTAssertTrue(store.cachedPairedDevices().isEmpty)

        var creds = StoredDeviceCredentials()
        creds.platform = .samsung
        creds.samsungToken = "hj3:2:5C0549CC32C18391F4B3A02DA188800E"
        store.setCredentials(creds, for: samsungCached.deviceId)

        let reloaded = CredentialStore(directory: tempDir)
        let pairedCached = reloaded.cachedPairedDevices()
        XCTAssertEqual(pairedCached.count, 1)
        XCTAssertEqual(pairedCached.first?.platform, .samsung)
        XCTAssertEqual(pairedCached.first?.name, "Living Room Samsung TV")
        XCTAssertEqual(pairedCached.first?.servicePort, 8000)

        reloaded.removeCredentials(for: samsungCached.deviceId)
        XCTAssertTrue(reloaded.cachedPairedDevices().isEmpty)
    }

    // MARK: - Android TV / Google TV Remote v2

    func testAndroidTVIdentitySecretAndProtobufFraming() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DansTVRemoteAndroidTVTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (mod, exp, perms) = try await Task.detached(priority: .userInitiated) {
            let id = try AndroidTVIdentity.loadOrCreate(directory: tempDir)
            let keyPath = tempDir.appendingPathComponent("androidtv_key.der").path
            let attrs = try FileManager.default.attributesOfItem(atPath: keyPath)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            return (id.clientModulus, id.clientExponent, perms)
        }.value

        XCTAssertEqual(mod.count, 256)
        XCTAssertEqual(exp, Data([0x01, 0x00, 0x01])) // 65537
        XCTAssertEqual(perms, 0o600)

        // Verify SHA-256 secret check byte matches computed first byte and rejects wrong PIN
        let fakeNonce = Data([0x12, 0x34])
        var hasher = CryptoKit.SHA256()
        hasher.update(data: mod)
        hasher.update(data: exp)
        hasher.update(data: mod)
        hasher.update(data: exp)
        hasher.update(data: fakeNonce)
        let expectedDigest = Data(hasher.finalize())
        let validPinHex = String(format: "%02X1234", expectedDigest[0])

        let secret = try AndroidTVIdentity.computePairingSecret(
            clientModulus: mod,
            clientExponent: exp,
            serverModulus: mod,
            serverExponent: exp,
            pinHex: validPinHex
        )
        XCTAssertEqual(secret, expectedDigest)

        let badPinHex = String(format: "%02X1234", expectedDigest[0] ^ 0xFF)
        XCTAssertThrowsError(
            try AndroidTVIdentity.computePairingSecret(
                clientModulus: mod,
                clientExponent: exp,
                serverModulus: mod,
                serverExponent: exp,
                pinHex: badPinHex
            )
        )

        // Verify varint-framed key inject protobuf
        let framed = AndroidTVProto.frame(AndroidTVProto.remoteKeyInject(keyCode: 23, direction: 3))
        let decoded = try XCTUnwrap(ProtoVarint.decode(from: framed))
        XCTAssertEqual(decoded.value, decoded.rest.count)
        let msg = ProtoReader(data: Data(decoded.rest))
        let keyInject = try XCTUnwrap(msg.first(10)?.dataValue.map { ProtoReader(data: $0) })
        XCTAssertEqual(keyInject.first(1)?.intValue, 23)
        XCTAssertEqual(keyInject.first(2)?.intValue, 3)
    }

    // MARK: - Vizio SmartCast

    func testVizioDeviceInfoAndKeyCodes() throws {
        let json = """
        {
          "ITEMS": [
            {
              "VALUE": {
                "NAME": "Family Room Vizio",
                "MODEL_NAME": "P65Q9-J01",
                "SERIAL_NUMBER": "LTM23456789"
              }
            }
          ]
        }
        """
        let info = try XCTUnwrap(VizioTVClient.parseDeviceInfoJSON(Data(json.utf8), host: "192.168.1.75", port: 7345))
        XCTAssertEqual(info.id, "LTM23456789")
        XCTAssertEqual(info.name, "Family Room Vizio")
        XCTAssertEqual(info.modelName, "P65Q9-J01")
        XCTAssertEqual(VizioTVClient.mapCommandToKeyCode("volume_up"), VizioKeyCode(codeset: 5, code: 1))
        XCTAssertEqual(VizioTVClient.mapCommandToKeyCode("input_source"), VizioKeyCode(codeset: 7, code: 1))
    }

    // MARK: - Sony Bravia

    func testSonyBraviaSystemInfoAppsAndIRCCSOAP() throws {
        let sysJSON = """
        {
          "result": [
            {
              "product": "TV",
              "model": "XR-65A80L",
              "name": "Living Room Bravia",
              "serial": "5001234",
              "macAddr": "AC:9B:0A:11:22:33"
            }
          ],
          "id": 1
        }
        """
        let info = try XCTUnwrap(SonyBraviaClient.parseSystemInfoJSON(Data(sysJSON.utf8), host: "192.168.1.77"))
        XCTAssertEqual(info.id, "5001234")
        XCTAssertEqual(info.name, "Living Room Bravia")
        XCTAssertEqual(info.model, "XR-65A80L")
        XCTAssertEqual(info.macAddress, "AC:9B:0A:11:22:33")

        let appsJSON = """
        {
          "result": [[
            {"title": "Netflix", "uri": "com.sony.dtv.com.netflix.ninja", "icon": "http://192.168.1.77/icon/nf.png"},
            {"title": "Apple TV", "uri": "com.sony.dtv.com.apple.atve.sony.appletv", "icon": "http://192.168.1.77/icon/atv.png"}
          ]],
          "id": 60
        }
        """
        let apps = SonyBraviaClient.parseApplicationListJSON(Data(appsJSON.utf8))
        XCTAssertEqual(apps.map(\.name), ["Apple TV", "Netflix"])
        XCTAssertEqual(apps[1].iconURL, "http://192.168.1.77/icon/nf.png")

        let code = try XCTUnwrap(SonyBraviaClient.irccCodes["volume_up"])
        let soap = SonyBraviaClient.buildIRCCSOAPEnvelope(code: code)
        XCTAssertTrue(soap.contains("<IRCCCode>\(code)</IRCCCode>"))
        XCTAssertTrue(soap.contains("urn:schemas-sony-com:service:IRCC:1"))
    }

    // MARK: - Samsung Legacy D/E/F (:55000) & LG NetCast (:8080)

    func testSamsungLegacy55000PacketsAndSSDP() throws {
        let auth = SamsungLegacyClient.buildAuthPacket(
            localIP: "192.168.1.20",
            uniqueId: "AA:BB:CC:DD:EE:09",
            remoteName: "Dan's TV Remote"
        )
        XCTAssertEqual(auth.first, 0x00)
        XCTAssertTrue(auth.contains(Data("iphone.iapp.samsung".utf8)))

        let keyPkt = SamsungLegacyClient.buildKeyPacket(key: "KEY_VOLUP")
        XCTAssertEqual(keyPkt.first, 0x00)
        XCTAssertTrue(keyPkt.contains(Data("KEY_VOLUP".utf8).base64EncodedData()))

        // Build synthetic grant/deny replies
        let app = Data("iapp.samsung".utf8)
        var granted = Data([0x00, UInt8(app.count), 0x00]) + app + Data([0x04, 0x00, 0x64, 0x00, 0x01, 0x00])
        XCTAssertEqual(SamsungLegacyClient.parseAuthResponse(granted), .granted)
        granted[granted.count - 2] = 0x00
        XCTAssertEqual(SamsungLegacyClient.parseAuthResponse(granted), .denied)

        let ssdpXML = "<root><device><friendlyName>Guest Samsung</friendlyName><manufacturer>Samsung Electronics</manufacturer><modelName>UN46ES6100</modelName><UDN>uuid:1234</UDN></device></root>"
        let info = try XCTUnwrap(SamsungLegacyClient.parseLegacySSDPXML(ssdpXML, host: "192.168.1.71"))
        XCTAssertEqual(info.name, "Guest Samsung")
        XCTAssertEqual(info.modelName, "UN46ES6100")
        XCTAssertEqual(info.os, "Orsay (Legacy)")
    }

    func testLGNetCastROAPAndUDAPPayloads() throws {
        let ssdpXML = "<root><device><friendlyName>Bedroom LG</friendlyName><manufacturer>LG Electronics</manufacturer><modelName>47LM6700</modelName><UDN>uuid:lg-nc-1</UDN></device></root>"
        let info = try XCTUnwrap(LGNetCastClient.parseSSDPDescriptionXML(ssdpXML, host: "192.168.1.72"))
        XCTAssertEqual(info.os, "NetCast")
        XCTAssertEqual(info.port, 8080)
        XCTAssertEqual(info.name, "Bedroom LG")

        // webOS SSDP should NOT match NetCast parser
        let webOSXML = "<root><device><friendlyName>LG webOS TV</friendlyName><manufacturer>LG Electronics</manufacturer><modelName>OLED55C3</modelName></device></root>"
        XCTAssertNil(LGNetCastClient.parseSSDPDescriptionXML(webOSXML, host: "192.168.1.73"))

        XCTAssertTrue(LGNetCastClient.buildAuthKeyRequestXML(udap: false).contains("<type>AuthKeyReq</type>"))
        XCTAssertTrue(LGNetCastClient.buildAuthSessionRequestXML(pin: "123456", udap: false).contains("<value>123456</value>"))
        XCTAssertEqual(LGNetCastClient.parseSessionID(from: "<envelope><session>987654321</session></envelope>"), "987654321")
        XCTAssertEqual(LGNetCastClient.mapCommandToKeyCode("volume_up"), 24)
        XCTAssertEqual(LGNetCastClient.mapCommandToKeyCode("input_source"), 47)
        XCTAssertTrue(LGNetCastClient.buildKeyCommandXML(code: 24, sessionId: "99", udap: false).contains("<session>99</session>"))
    }

    // MARK: - Hisense VIDAA OS (MQTTS :36669)

    func testHisenseVIDAAMQTTCodecAndSSDP() throws {
        // Remaining length encoding/decoding round-trip (single and multi-byte)
        for sampleLen in [0, 42, 127, 128, 300, 16384] {
            let encoded = MQTTPacketCodec.encodeRemainingLength(sampleLen)
            let decoded = try XCTUnwrap(MQTTPacketCodec.decodeRemainingLength(encoded, startingAt: 0))
            XCTAssertEqual(decoded.length, sampleLen)
            XCTAssertEqual(decoded.bytesConsumed, encoded.count)
        }

        let connectPkt = MQTTPacketCodec.buildConnect(clientId: "RemoteApp_aabbccddeeff", username: "hisenseservice", password: "multimqttservice")
        XCTAssertEqual(connectPkt.first, 0x10)
        XCTAssertTrue(connectPkt.contains(Data("MQTT".utf8)))
        XCTAssertTrue(connectPkt.contains(Data("hisenseservice".utf8)))

        XCTAssertEqual(MQTTPacketCodec.parseConnAck(Data([0x20, 0x02, 0x00, 0x00])), 0x00)
        XCTAssertNil(MQTTPacketCodec.parseConnAck(Data([0x10, 0x02, 0x00, 0x00])))

        let pub = MQTTPacketCodec.buildPublish(topic: "/remoteapp/tv/remote_service/id/actions/sendkey", payload: "KEY_VOLUMEUP")
        let parsed = try XCTUnwrap(MQTTPacketCodec.parsePublish(pub))
        XCTAssertEqual(parsed.topic, "/remoteapp/tv/remote_service/id/actions/sendkey")
        XCTAssertEqual(parsed.payload, "KEY_VOLUMEUP")

        let xml = "<root><device><friendlyName>Den Hisense</friendlyName><manufacturer>Hisense</manufacturer><modelName>55U7K</modelName><UDN>uuid:his-1</UDN></device></root>"
        let info = try XCTUnwrap(HisenseVIDAAClient.parseSSDPDescriptionXML(xml, host: "192.168.1.80"))
        XCTAssertEqual(info.name, "Den Hisense")
        XCTAssertEqual(info.os, "VIDAA OS")
        XCTAssertEqual(info.port, 36669)
        XCTAssertEqual(HisenseVIDAAClient.mapCommandToKey("volume_up"), "KEY_VOLUMEUP")
        XCTAssertEqual(HisenseVIDAAClient.mapCommandToKey("input_source"), "KEY_SOURCE")
    }

    // MARK: - Philips JointSpace (Saphi :1925 & Android/Titan OS :1926)

    func testPhilipsJointSpaceSystemDigestAndPairingCrypto() throws {
        let titanJSON = """
        {
          "name": "Lounge Philips OLED",
          "model": "55OLED809",
          "serialnumber": "PH998877",
          "os_type": "Linux",
          "api_version": {"major": 6, "minor": 4, "patch": 0},
          "featuring": {"systemfeatures": {"secured_transport": "true", "pairing_type": "digest_auth_pairing"}}
        }
        """
        let info = try XCTUnwrap(PhilipsTVClient.parseSystemJSON(Data(titanJSON.utf8), host: "192.168.1.81", probedPort: 1926, fallbackVersion: 6))
        XCTAssertEqual(info.name, "Lounge Philips OLED")
        XCTAssertEqual(info.port, 1926)
        XCTAssertTrue(info.requiresPairing)
        XCTAssertTrue(info.os.contains("Titan"))

        let sig = try XCTUnwrap(PhilipsTVClient.computePairingSignature(timestamp: 1234567890, pin: "4321"))
        XCTAssertEqual(Data(base64Encoded: sig)?.count, 20) // SHA-1 HMAC = 20 bytes

        let challenge = #"Digest realm="Philips TV", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", qop="auth", opaque="5ccc069c403ebaf9f0171e9517f40e41""#
        let authHeader = try XCTUnwrap(PhilipsTVClient.buildDigestAuthorizationHeader(
            wwwAuthenticate: challenge,
            username: "danstv_1234",
            password: "secret_key",
            method: "POST",
            uri: "/6/input/key",
            cnonce: "0a4f113b"
        ))
        XCTAssertTrue(authHeader.hasPrefix("Digest "))
        XCTAssertTrue(authHeader.contains(#"username="danstv_1234""#))
        XCTAssertTrue(authHeader.contains(#"realm="Philips TV""#))
        XCTAssertTrue(authHeader.contains("qop=auth"))

        XCTAssertEqual(PhilipsTVClient.mapCommandToKey("select"), "Confirm")
        XCTAssertEqual(PhilipsTVClient.mapCommandToKey("guide"), "TVGuide")
        let appsJSON = #"{"applications":[{"id":"com.netflix.ninja","label":"Netflix"},{"id":"com.google.android.youtube.tv","label":"YouTube"}]}"#
        XCTAssertEqual(PhilipsTVClient.parseApplicationsJSON(Data(appsJSON.utf8)).map(\.name), ["Netflix", "YouTube"])
    }

    // MARK: - Panasonic VIERA (:55000 Classic & 2018+ Encrypted)

    func testPanasonicVieraDDDXMLSOAPAndEncryptedRoundTrip() throws {
        let dddXML = """
        <root><device>
          <friendlyName>Cinema VIERA</friendlyName>
          <manufacturer>Panasonic</manufacturer>
          <modelName>TX-55GZ1000</modelName>
          <UDN>uuid:4d454930-0100-1000-8001-aabbccddeeff</UDN>
        </device></root>
        """
        let info = try XCTUnwrap(PanasonicVieraClient.parseDDDXML(dddXML, host: "192.168.1.82"))
        XCTAssertEqual(info.name, "Cinema VIERA")
        XCTAssertEqual(info.model, "TX-55GZ1000")
        XCTAssertEqual(info.port, 55000)

        let soap = PanasonicVieraClient.buildSOAPEnvelope(action: "X_SendKey", innerXML: "<X_KeyEvent>NRC_VOLUP-ONOFF</X_KeyEvent>")
        XCTAssertTrue(soap.contains("urn:panasonic-com:service:p00NetworkControl:1"))
        XCTAssertTrue(soap.contains("NRC_VOLUP-ONOFF"))
        XCTAssertEqual(PanasonicVieraClient.mapCommandToKey("input_source"), "NRC_CHG_INPUT-ONOFF")

        // Verify 2018+ AES-128-CBC + HMAC-SHA256 session key derivation & payload round-trip
        let iv = Data((0..<16).map { UInt8($0 + 0x10) })
        let keys = try XCTUnwrap(PanasonicVieraCrypto.deriveSessionKeys(fromKeyData: iv))
        XCTAssertEqual(keys.aesKey.count, 16)
        XCTAssertEqual(keys.hmacKey.count, 32)
        // First 4 bytes of aesKey are bitwise NOT of iv[3], iv[2], iv[1], iv[0]
        XCTAssertEqual(keys.aesKey[0], ~iv[3])
        XCTAssertEqual(keys.aesKey[3], ~iv[0])

        let secretXML = "<X_AppId>app123</X_AppId><X_EncKey>AAAAAAAAAAAAAAAAAAAAAA==</X_EncKey>"
        let encrypted = try XCTUnwrap(PanasonicVieraCrypto.encryptPayload(secretXML, keys: keys, randomPrefix: Data(repeating: 0x42, count: 12)))
        let decrypted = try XCTUnwrap(PanasonicVieraCrypto.decryptPayload(encrypted, keys: keys))
        XCTAssertEqual(decrypted, secretXML)
    }

    // MARK: - Vestel Smart Center (:56789) & Sharp Aquos (:10002)

    func testVestelSmartCenterAndSharpAquosProtocolFraming() throws {
        let vestelXML = "<root><device><friendlyName>Kitchen Toshiba</friendlyName><manufacturer>Vestel</manufacturer><modelName>MB180</modelName><UDN>uuid:vestel-1</UDN></device></root>"
        let vInfo = try XCTUnwrap(VestelTVClient.parseSSDPDescriptionXML(vestelXML, host: "192.168.1.83"))
        XCTAssertEqual(vInfo.name, "Kitchen Toshiba")
        XCTAssertEqual(vInfo.port, 56789)
        XCTAssertEqual(VestelTVClient.mapCommandToKeyCode("volume_up"), 1016)
        XCTAssertEqual(VestelTVClient.mapCommandToKeyCode("select"), 1053)
        XCTAssertEqual(VestelTVClient.buildRemoteKeyXML(code: 1016), "<?xml version='1.0' ?><remote><key code='1016'/></remote>")

        // Sharp Aquos exact 9-byte padded ASCII commands
        XCTAssertEqual(SharpAquosClient.formatCommand("POWR", param: "1"), "POWR1   \r")
        XCTAssertEqual(SharpAquosClient.mapCommandToAquosString("turn_off"), "POWR0   \r")
        XCTAssertEqual(SharpAquosClient.mapCommandToAquosString("hdmi2"), "IAVD2   \r")
        XCTAssertEqual(SharpAquosClient.mapCommandToAquosString("up"), "RCKY41  \r")
        XCTAssertEqual(SharpAquosClient.mapCommandToAquosString("volume_up"), "RCKY33  \r")
        XCTAssertEqual(SharpAquosClient.parseCredentialInput("admin:secret").username, "admin")
        XCTAssertEqual(SharpAquosClient.parseCredentialInput("admin:secret").password, "secret")
        XCTAssertTrue(SharpAquosClient.isValidAquosProbeReply("Login:\r\n").requiresAuth)
        XCTAssertTrue(SharpAquosClient.isValidAquosProbeReply("1\r").valid)
        XCTAssertFalse(SharpAquosClient.isValidAquosProbeReply("HTTP/1.1 400").valid)
    }

    // MARK: - AV Receivers & Soundbars (Denon/Marantz, Yamaha, Sonos, Onkyo/Pioneer, Samsung & LG Soundbars)

    func testAudioReceiverAndSoundbarProtocolsAndLinkedAudioPersistence() throws {
        // 1. Denon / Marantz AVR
        let denonXML = "<Device_Info><FriendlyName>Theater Denon</FriendlyName><ModelName>AVR-X3800H</ModelName><MacAddress>001122334455</MacAddress></Device_Info>"
        let denonInfo = try XCTUnwrap(DenonMarantzClient.parseSSDPOrDeviceXML(denonXML, host: "192.168.1.90"))
        XCTAssertEqual(denonInfo.name, "Theater Denon")
        XCTAssertEqual(denonInfo.platform, .denonMarantz)
        XCTAssertEqual(DenonMarantzClient.mapCommandToAVRCode("volume_up"), "MVUP")
        XCTAssertEqual(DenonMarantzClient.mapCommandToAVRCode("turn_off"), "PWSTANDBY")

        // 2. Yamaha MusicCast
        let yamahaJSON = Data(#"{"response_code":0,"model_name":"RX-V6A","device_id":"00A0DE123456","api_version":2.08}"#.utf8)
        let yamahaInfo = try XCTUnwrap(YamahaMusicCastClient.parseDeviceInfoJSON(yamahaJSON, host: "192.168.1.91"))
        XCTAssertEqual(yamahaInfo.name, "Yamaha RX-V6A")
        XCTAssertEqual(yamahaInfo.platform, .yamaha)
        XCTAssertEqual(YamahaMusicCastClient.mapCommandToYXCPath("volume_up"), "/YamahaExtendedControl/v1/main/setVolume?volume=up&step=3")

        // 3. Sonos
        let sonosXML = "<root><device><roomName>Living Room</roomName><modelName>Sonos Arc</modelName><UDN>uuid:RINCON_000E5812345601400</UDN><softwareVersion>16.1</softwareVersion></device></root>"
        let sonosInfo = try XCTUnwrap(SonosClient.parseDeviceDescriptionXML(sonosXML, host: "192.168.1.92"))
        XCTAssertEqual(sonosInfo.name, "Living Room (Sonos)")
        XCTAssertEqual(sonosInfo.id, "RINCON_000E5812345601400")
        let soap = SonosClient.buildSOAPEnvelope(service: "urn:schemas-upnp-org:service:RenderingControl:1", action: "SetRelativeVolume", body: "<Adjustment>3</Adjustment>")
        XCTAssertTrue(soap.contains("u:SetRelativeVolume"))

        // 4. Onkyo / Pioneer eISCP
        let eiscp = OnkyoPioneerClient.buildEISCPPacket(command: "MVLUP")
        XCTAssertEqual(String(decoding: eiscp.prefix(4), as: UTF8.self), "ISCP")
        XCTAssertEqual(eiscp.count, 16 + 8)
        let onkyoInfo = try XCTUnwrap(OnkyoPioneerClient.parseECNResponse("!1ECNTX-NR6100/60128/DX/0009B0112233", host: "192.168.1.93"))
        XCTAssertEqual(onkyoInfo.name, "Onkyo TX-NR6100")
        XCTAssertEqual(OnkyoPioneerClient.mapCommandToEISCP("mute"), "AMTTG")

        // 5. Samsung Soundbar WAM
        let encodedUIC = SamsungSoundbarClient.encodeUICCommand("<name>SetVolume</name><p type=\"dec\" name=\"volume\" val=\"15\"/>")
        XCTAssertTrue(encodedUIC.contains("%3Cname%3ESetVolume%3C/name%3E"))
        XCTAssertFalse(encodedUIC.contains("%2F"))
        let sbXML = "<UIC><response result=\"ok\"><spkname><![CDATA[Living Room Q990]]></spkname></response></UIC>"
        let sbInfo = try XCTUnwrap(SamsungSoundbarClient.parseSpkNameXML(sbXML, host: "192.168.1.94"))
        XCTAssertEqual(sbInfo.name, "Living Room Q990")

        // 6. LG Soundbar Temescal AES-256-CBC round-trip
        let lgJSON = #"{"cmd":"set","data":{"i_vol":22},"msg":"SPK_LIST_VIEW_INFO"}"#
        let lgFrame = try LGSoundbarClient.encryptPacket(lgJSON)
        XCTAssertEqual(lgFrame.first, 0x10)
        let cipherLen = Int(UInt32(lgFrame[1]) << 24 | UInt32(lgFrame[2]) << 16 | UInt32(lgFrame[3]) << 8 | UInt32(lgFrame[4]))
        XCTAssertEqual(lgFrame.count, 5 + cipherLen)
        XCTAssertEqual(LGSoundbarClient.decryptPayload(lgFrame.dropFirst(5)), lgJSON)

        // 7. Linked Audio Device persistence
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("audio-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store1 = CredentialStore(directory: tmpDir)
        store1.setLinkedAudioDeviceId(sonosInfo.id, for: "apple-tv-1")
        let store2 = CredentialStore(directory: tmpDir)
        XCTAssertEqual(store2.linkedAudioDeviceId(for: "apple-tv-1"), sonosInfo.id)
        store2.setLinkedAudioDeviceId(nil, for: "apple-tv-1")
        let store3 = CredentialStore(directory: tmpDir)
        XCTAssertNil(store3.linkedAudioDeviceId(for: "apple-tv-1"))
    }

    func testRokuMediaPlayerPhotoSlideshowAndScreensaverNowPlaying() {
        // 1. Roku Media Player running USB image rotation where /query/media-player reports state="close"
        let rmpActiveXML = Data(#"<active-app><app id="2213" type="appl">Roku Media Player</app></active-app>"#.utf8)
        let closedPlayerXML = Data(#"<player error="false" state="close"/>"#.utf8)
        let rmpActive = RokuTVClient.parseActiveAppFullXML(rmpActiveXML)
        let rmpNP = RokuTVClient.buildNowPlayingInfo(active: rmpActive, media: RokuTVClient.parseMediaPlayerXML(closedPlayerXML))
        XCTAssertEqual(rmpNP.title, "Roku Media Player")
        XCTAssertEqual(rmpNP.artist, "USB / Local Media")
        XCTAssertEqual(rmpNP.deviceState, "Active")
        XCTAssertEqual(rmpNP.appId, "2213")

        // 2. Explicit photo slideshow state
        let photoPlayerXML = Data(#"<player error="false" state="photo"><plugin id="2213" name="Roku Media Player"/></player>"#.utf8)
        let photoNP = RokuTVClient.buildNowPlayingInfo(active: rmpActive, media: RokuTVClient.parseMediaPlayerXML(photoPlayerXML))
        XCTAssertEqual(photoNP.deviceState, "Playing")
        XCTAssertEqual(photoNP.mediaType, "Photo")
        XCTAssertEqual(photoNP.artist, "Photo Slideshow")

        // 3. Screensaver on Roku Home
        let ssXML = Data(#"<active-app><app>Roku</app><screensaver id="55545" type="ssvr">Photo Streams</screensaver></active-app>"#.utf8)
        let ssNP = RokuTVClient.buildNowPlayingInfo(active: RokuTVClient.parseActiveAppFullXML(ssXML), media: RokuTVClient.parseMediaPlayerXML(closedPlayerXML))
        XCTAssertEqual(ssNP.title, "Photo Streams")
        XCTAssertEqual(ssNP.deviceState, "Playing")

        // 4. Plain Roku Home remains Idle
        let homeXML = Data(#"<active-app><app>Roku</app></active-app>"#.utf8)
        let homeNP = RokuTVClient.buildNowPlayingInfo(active: RokuTVClient.parseActiveAppFullXML(homeXML), media: RokuTVClient.parseMediaPlayerXML(closedPlayerXML))
        XCTAssertNil(homeNP.title)
        XCTAssertEqual(homeNP.deviceState, "Idle")
    }
}
