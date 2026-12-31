import XCTest
@testable import DansTVRemote

final class ProtocolAndStateTests: XCTestCase {

    // MARK: - BigUInt

    func testBigUIntArithmeticAndModPow() {
        let a = BigUInt(hexString: "123456789ABCDEF0123456789ABCDEF0")!
        let b = BigUInt(hexString: "0FEDCBA9876543210FEDCBA987654321")!

        // Add & subtract round-trip
        let sum = a + b
        XCTAssertEqual(sum - b, a)
        XCTAssertEqual(sum - a, b)

        // Multiply & modulo
        let smallA = BigUInt(123_456_789)
        let smallB = BigUInt(987_654_321)
        let prod = smallA * smallB
        XCTAssertEqual(prod, BigUInt(123_456_789 * 987_654_321))
        XCTAssertEqual(prod % smallA, .zero)
        XCTAssertEqual((prod + BigUInt(42)) % smallA, BigUInt(42))

        // Modular exponentiation:
        // 5^9 mod 19 = 1, so 5^117 = (5^9)^13 mod 19 = 1; and 2^10 mod 19 = 1024 mod 19 = 17
        XCTAssertEqual(BigUInt(5).modPow(exponent: BigUInt(117), modulus: BigUInt(19)), BigUInt(1))
        XCTAssertEqual(BigUInt(2).modPow(exponent: BigUInt(10), modulus: BigUInt(19)), BigUInt(17))

        // Big-endian data round-trip with minLength padding
        let padded = BigUInt(0x0102).toBigEndianData(minLength: 8)
        XCTAssertEqual(padded.count, 8)
        XCTAssertEqual(padded, Data([0, 0, 0, 0, 0, 0, 0x01, 0x02]))
        XCTAssertEqual(BigUInt(bigEndianData: padded), BigUInt(0x0102))
    }

    // MARK: - TLV8

    func testTLV8MultiFragmentRoundTrip() {
        let bigPayload = Data((0..<600).map { UInt8($0 & 0xFF) })
        let encoded = TLV8.write([
            (.seqNo, Data([0x03])),
            (.publicKey, bigPayload),
            (.flags, Data()),
        ])

        // 600 bytes requires 3 fragments (255 + 255 + 90)
        // seqNo: 3 bytes, publicKey: (2+255)+(2+255)+(2+90)=606 bytes, flags: 2 bytes -> 611 bytes
        XCTAssertEqual(encoded.count, 611)

        let decoded = TLV8.read(encoded)
        XCTAssertEqual(decoded[TLVTag.seqNo.rawValue], Data([0x03]))
        XCTAssertEqual(decoded[TLVTag.publicKey.rawValue], bigPayload)
        XCTAssertEqual(decoded[TLVTag.flags.rawValue], Data())
    }

    // MARK: - OPACK

    func testOPACKRoundTripPrimitivesNestedAndBackReferences() throws {
        let uuid = UUID()
        let longString = String(repeating: "AppleTV-", count: 10) // 80 bytes (> 0x20)
        let longData = Data((0..<128).map { UInt8($0) })

        // > 15 items to exercise 0x03 terminator sentinel
        let bigArray: [OPACKValue] = (0..<20).map { .int(Int64($0 * 100)) }

        var bigDict: [String: OPACKValue] = [:]
        for i in 0..<18 {
            bigDict["key_\(i)"] = .string(i % 2 == 0 ? longString : "val_\(i)")
        }
        bigDict["nullVal"] = .null
        bigDict["boolTrue"] = .bool(true)
        bigDict["boolFalse"] = .bool(false)
        bigDict["smallInt"] = .int(7)
        bigDict["u16Int"] = .uint(5000)
        bigDict["u32Int"] = .uint(100_000)
        bigDict["doubleVal"] = .double(3.14159)
        bigDict["uuidVal"] = .uuid(uuid)
        bigDict["dataVal"] = .data(longData)
        bigDict["dataDup"] = .data(longData) // triggers object back-reference
        bigDict["arrVal"] = .array(bigArray)

        let packed = OPACK.pack(.dict(bigDict))
        let unpacked = try OPACK.unpack(packed)

        guard let d = unpacked.dictValue else {
            return XCTFail("Expected top-level dict")
        }
        XCTAssertEqual(d["nullVal"], .null)
        XCTAssertEqual(d["boolTrue"], .bool(true))
        XCTAssertEqual(d["boolFalse"], .bool(false))
        XCTAssertEqual(d["smallInt"]?.intValue, 7)
        XCTAssertEqual(d["u16Int"]?.intValue, 5000)
        XCTAssertEqual(d["u32Int"]?.intValue, 100_000)
        if case .double(let dbl) = d["doubleVal"] {
            XCTAssertEqual(dbl, 3.14159, accuracy: 1e-9)
        } else {
            XCTFail("Expected double")
        }
        XCTAssertEqual(d["uuidVal"], .uuid(uuid))
        XCTAssertEqual(d["dataVal"], .data(longData))
        XCTAssertEqual(d["dataDup"], .data(longData))
        XCTAssertEqual(d["key_0"], .string(longString))
        XCTAssertEqual(d["key_2"], .string(longString))
        XCTAssertEqual(d["arrVal"]?.arrayValue?.count, 20)
        XCTAssertEqual(d["arrVal"]?.arrayValue?.last?.intValue, 1900)
    }

    // MARK: - HAP Crypto & Session Framing

    func testHAPChaCha20BothNonceModesAndTamperDetection() throws {
        let keyA = Data((0..<32).map { UInt8($0) })
        let keyB = Data((32..<64).map { UInt8($0) })
        let plaintext = Data("Hello Apple TV!".utf8)
        let aad = Data([0x01, 0x02, 0x03, 0x04])

        for mode in [HAPChaCha20Cipher.NonceMode.padded8Byte, .raw12Byte] {
            let sender = HAPChaCha20Cipher(outKey: keyA, inKey: keyB, mode: mode)
            let receiver = HAPChaCha20Cipher(outKey: keyB, inKey: keyA, mode: mode)

            let ct1 = try sender.encrypt(plaintext, aad: aad)
            let ct2 = try sender.encrypt(plaintext, aad: aad)
            XCTAssertNotEqual(ct1, ct2, "Incrementing counter must produce distinct ciphertexts")

            XCTAssertEqual(try receiver.decrypt(ct1, aad: aad), plaintext)
            XCTAssertEqual(try receiver.decrypt(ct2, aad: aad), plaintext)

            // Tampering with ciphertext must fail authentication
            var tampered = ct1
            tampered[0] ^= 0xFF
            let freshReceiver = HAPChaCha20Cipher(outKey: keyB, inKey: keyA, mode: mode)
            XCTAssertThrowsError(try freshReceiver.decrypt(tampered, aad: aad))
        }
    }

    func testHAPSessionMultiChunkStreamingReassembly() throws {
        let outKey = Data((0..<32).map { UInt8($0 ^ 0x5A) })
        let inKey = Data((0..<32).map { UInt8($0 ^ 0xA5) })

        let client = HAPSession()
        client.enable(outputKey: outKey, inputKey: inKey)

        let server = HAPSession()
        server.enable(outputKey: inKey, inputKey: outKey)

        // 3500 bytes spans 4 HAP frames (1024 + 1024 + 1024 + 428)
        let payload = Data((0..<3500).map { UInt8($0 % 251) })
        let wire = try client.encrypt(payload)
        XCTAssertEqual(wire.count, 3500 + 4 * (2 + 16))

        // Feed arbitrary 13-byte slices to verify incremental buffer reassembly
        var reassembled = Data()
        var offset = 0
        while offset < wire.count {
            let end = min(wire.count, offset + 13)
            let chunk = Data(wire[offset..<end])
            reassembled.append(try server.decrypt(chunk))
            offset = end
        }
        XCTAssertEqual(reassembled, payload)
    }

    func testHAPHKDFAndSRPInvalidServerKeyRejection() {
        let derived = hapHKDF(salt: "Control-Salt", info: "Control-Read-Encryption-Key", secret: Data(repeating: 0x42, count: 32), length: 32)
        XCTAssertEqual(derived.count, 32)
        XCTAssertEqual(
            derived,
            hapHKDF(salt: "Control-Salt", info: "Control-Read-Encryption-Key", secret: Data(repeating: 0x42, count: 32), length: 32)
        )

        let srp = HAPSRPClient(pin: "1234", privateKeyBytes: Data([0x01, 0x02, 0x03, 0x04]))
        XCTAssertThrowsError(try srp.process(serverPublicKey: Data([0x00]), salt: Data(repeating: 0x01, count: 16)))
    }

    // MARK: - MiniProtobuf & MRP Models

    func testProtoWriterReaderAndVarintFraming() {
        var w = ProtoWriter()
        w.writeInt(field: 1, value: 42)
        w.writeBool(field: 2, value: true)
        w.writeDouble(field: 3, value: 123.456)
        w.writeString(field: 4, value: "Netflix")
        w.writeMessage(field: 5) { sub in
            sub.writeString(field: 1, value: "nested")
        }

        let framed = ProtoVarint.encode(w.data.count) + w.data
        guard let (len, rest) = ProtoVarint.decode(from: framed) else {
            return XCTFail("Failed to decode varint")
        }
        XCTAssertEqual(len, w.data.count)
        XCTAssertEqual(Data(rest), w.data)

        let r = ProtoReader(data: Data(rest))
        XCTAssertEqual(r.first(1)?.intValue, 42)
        XCTAssertEqual(r.first(2)?.boolValue, true)
        XCTAssertEqual(r.first(3)?.doubleValue ?? 0, 123.456, accuracy: 1e-9)
        XCTAssertEqual(r.first(4)?.stringValue, "Netflix")
        let nested = r.first(5)?.dataValue.map { ProtoReader(data: $0) }
        XCTAssertEqual(nested?.first(1)?.stringValue, "nested")
    }

    func testMRPContentMetadataMergePreservesExistingFields() {
        var base = MRPContentMetadata()
        base.title = "Stranger Things"
        base.duration = 3600
        base.elapsedTime = 120
        base.playbackRate = 1.0

        var partialUpdate = MRPContentMetadata()
        partialUpdate.elapsedTime = 240
        partialUpdate.playbackRate = 0.0

        base.merge(from: partialUpdate)
        XCTAssertEqual(base.title, "Stranger Things")
        XCTAssertEqual(base.duration, 3600)
        XCTAssertEqual(base.elapsedTime, 240)
        XCTAssertEqual(base.playbackRate, 0.0)
    }

    // MARK: - RTI Binary Plist Payloads

    func testRTIPayloadBuildersProduceValidBinaryPlists() throws {
        let sessionUUID = Data(repeating: 0xAB, count: 16)
        let payloads: [(String, Data)] = [
            ("input", RTIPayloadHelper.buildInputTextPayload(sessionUUID: sessionUUID, text: "hello")),
            ("clear", RTIPayloadHelper.buildClearTextPayload(sessionUUID: sessionUUID)),
            ("replace", RTIPayloadHelper.buildReplaceTextPayload(sessionUUID: sessionUUID, text: "world")),
        ]

        for (label, data) in payloads {
            XCTAssertTrue(data.starts(with: Data("bplist00".utf8)), "\(label) should start with bplist00")
            var format: PropertyListSerialization.PropertyListFormat = .xml
            let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
            XCTAssertEqual(format, .binary)
            let dict = try XCTUnwrap(plist as? [String: Any])
            XCTAssertEqual(dict["$archiver"] as? String, "RTIKeyedArchiver")
            XCTAssertEqual(dict["$version"] as? Int, 100000)
            let objects = try XCTUnwrap(dict["$objects"] as? [Any])
            XCTAssertEqual(objects.first as? String, "$null")
        }
    }

    // MARK: - CredentialStore

    func testCredentialStorePersistenceAndPermissions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DansTVRemoteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let deviceId = "AA:BB:CC:DD:EE:FF"
        let store = CredentialStore(directory: tempDir)
        let creds = StoredDeviceCredentials(
            companion: HAPCredentials(
                ltpk: Data(repeating: 1, count: 32),
                ltsk: Data(repeating: 2, count: 32),
                atvId: Data("atv-id".utf8),
                clientId: Data("client-id".utf8)
            ),
            airplay: HAPCredentials(
                ltpk: Data(repeating: 3, count: 32),
                ltsk: Data(repeating: 4, count: 32),
                atvId: Data("ap-atv-id".utf8),
                clientId: Data("ap-client-id".utf8)
            )
        )

        store.setCredentials(creds, for: deviceId)
        store.rememberHost("192.168.1.50")
        store.rememberHost("192.168.1.50") // duplicate ignored
        store.setAppOrder(["com.netflix.Netflix", "com.google.ios.youtube"], for: deviceId)

        // Verify 0600 permissions on native_credentials.json
        let credsPath = tempDir.appendingPathComponent("native_credentials.json").path
        let attrs = try FileManager.default.attributesOfItem(atPath: credsPath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        // Reload in a fresh CredentialStore instance
        let reloaded = CredentialStore(directory: tempDir)
        XCTAssertEqual(reloaded.credentials(for: deviceId)?.companion, creds.companion)
        XCTAssertEqual(reloaded.credentials(for: deviceId)?.airplay, creds.airplay)
        XCTAssertEqual(reloaded.knownHosts, ["192.168.1.50"])
        XCTAssertEqual(reloaded.appOrder(for: deviceId), ["com.netflix.Netflix", "com.google.ios.youtube"])

        // Removal persists
        reloaded.removeCredentials(for: deviceId)
        let afterRemove = CredentialStore(directory: tempDir)
        XCTAssertNil(afterRemove.credentials(for: deviceId))
    }

    // MARK: - AirPlayMRPClient Now Playing State Machine

    private func makeSetStateProtobuf(
        bundleId: String,
        displayName: String,
        playbackState: Int64,
        itemId: String? = nil,
        title: String? = nil,
        duration: Double? = nil,
        elapsed: Double? = nil,
        artwork: Data? = nil
    ) -> Data {
        MRPMessageBuilder.wrap(type: .setState, extensionField: 9) { state in
            state.writeInt(field: 6, value: playbackState)
            state.writeMessage(field: 9) { path in
                path.writeMessage(field: 2) { client in
                    client.writeString(field: 2, value: bundleId)
                    client.writeString(field: 7, value: displayName)
                }
                path.writeMessage(field: 3) { player in
                    player.writeString(field: 1, value: "MediaRemote-DefaultPlayer")
                }
            }
            if let itemId {
                state.writeMessage(field: 3) { queue in
                    queue.writeInt(field: 1, value: 0)
                    queue.writeMessage(field: 2) { item in
                        item.writeString(field: 1, value: itemId)
                        item.writeMessage(field: 2) { meta in
                            if let title { meta.writeString(field: 1, value: title) }
                            if let duration { meta.writeDouble(field: 14, value: duration) }
                            if let elapsed { meta.writeDouble(field: 35, value: elapsed) }
                        }
                        if let artwork { item.writeBytes(field: 3, value: artwork) }
                    }
                }
            }
        }
    }

    func testMRPStatePrefersPausedNetflixOverIdleDefaultTVMusic() async {
        let client = AirPlayMRPClient(host: "127.0.0.1", port: 7000)

        // 1. tvOS announces default com.apple.TVMusic in state 2 with no metadata -> Idle
        let idleMusic = makeSetStateProtobuf(
            bundleId: "com.apple.TVMusic",
            displayName: "Music",
            playbackState: 2
        )
        await client.handleMRPProtobuf(idleMusic)

        let snap1 = await client.buildNowPlayingSnapshot()
        XCTAssertEqual(snap1.deviceState, "Idle")
        XCTAssertNil(snap1.appId)

        // 2. Netflix enters Paused (state 2) without metadata -> Paused, not masked by idle Music
        let netflixPaused = makeSetStateProtobuf(
            bundleId: "com.netflix.Netflix",
            displayName: "Netflix",
            playbackState: 2
        )
        await client.handleMRPProtobuf(netflixPaused)

        let snap2 = await client.buildNowPlayingSnapshot()
        XCTAssertEqual(snap2.deviceState, "Paused")
        XCTAssertEqual(snap2.appId, "com.netflix.Netflix")
        XCTAssertEqual(snap2.appName, "Netflix")
    }

    func testMRPUpdateContentItemMergesMetadataAndPreservesArtwork() async {
        let client = AirPlayMRPClient(host: "127.0.0.1", port: 7000)
        let fakeArt = Data([0x89, 0x50, 0x4E, 0x47])

        let initial = makeSetStateProtobuf(
            bundleId: "com.google.ios.youtube",
            displayName: "YouTube",
            playbackState: 1,
            itemId: "yt-123",
            title: "Demo Video",
            duration: 600,
            elapsed: 15,
            artwork: fakeArt
        )
        await client.handleMRPProtobuf(initial)

        // Partial update containing only updated elapsedTime (no title/duration/artwork)
        let updateMsg = MRPMessageBuilder.wrap(type: .updateContentItem, extensionField: 60) { upd in
            upd.writeMessage(field: 1) { item in
                item.writeString(field: 1, value: "yt-123")
                item.writeMessage(field: 2) { meta in
                    meta.writeDouble(field: 35, value: 90)
                }
            }
            upd.writeMessage(field: 2) { path in
                path.writeMessage(field: 2) { c in
                    c.writeString(field: 2, value: "com.google.ios.youtube")
                }
                path.writeMessage(field: 3) { p in
                    p.writeString(field: 1, value: "MediaRemote-DefaultPlayer")
                }
            }
        }
        await client.handleMRPProtobuf(updateMsg)

        let snap = await client.buildNowPlayingSnapshot()
        XCTAssertEqual(snap.deviceState, "Playing")
        XCTAssertEqual(snap.title, "Demo Video")
        XCTAssertEqual(snap.totalTime, 600)
        XCTAssertEqual(snap.position, 90)
        XCTAssertEqual(snap.artworkBase64, fakeArt.base64EncodedString())
    }

    private final class SendableBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: T
        init(_ value: T) { _value = value }
        func withLock<R>(_ body: (inout T) -> R) -> R {
            lock.lock()
            defer { lock.unlock() }
            return body(&_value)
        }
    }

    func testMRPKeyboardFocusNotifications() async {
        let client = AirPlayMRPClient(host: "127.0.0.1", port: 7000)
        let states = SendableBox<[Bool]>([])
        await client.setKeyboardFocusHandler { focused in
            states.withLock { $0.append(focused) }
        }

        let beginEditing = MRPMessageBuilder.wrap(type: .keyboardMessage, extensionField: 28) { kb in
            kb.writeInt(field: 1, value: 3) // DidBeginEditing
        }
        let endEditing = MRPMessageBuilder.wrap(type: .keyboardMessage, extensionField: 28) { kb in
            kb.writeInt(field: 1, value: 6) // DidEndEditing
        }

        await client.handleMRPProtobuf(beginEditing)
        await client.handleMRPProtobuf(endEditing)

        let recorded = states.withLock { $0 }
        XCTAssertEqual(recorded, [true, false])
    }

    private func makeSetNowPlayingClientProtobuf(bundleId: String, displayName: String? = nil) -> Data {
        MRPMessageBuilder.wrap(type: .setNowPlayingClient, extensionField: 50) { msg in
            msg.writeMessage(field: 1) { client in
                client.writeString(field: 2, value: bundleId)
                if let displayName { client.writeString(field: 7, value: displayName) }
            }
        }
    }

    private func makeSetNowPlayingPlayerProtobuf(bundleId: String, playerId: String) -> Data {
        MRPMessageBuilder.wrap(type: .setNowPlayingPlayer, extensionField: 51) { msg in
            msg.writeMessage(field: 1) { path in
                path.writeMessage(field: 2) { client in
                    client.writeString(field: 2, value: bundleId)
                }
                path.writeMessage(field: 3) { player in
                    player.writeString(field: 1, value: playerId)
                }
            }
        }
    }

    private func makeUpdateClientProtobuf(bundleId: String, displayName: String) -> Data {
        MRPMessageBuilder.wrap(type: .updateClient, extensionField: 59) { msg in
            msg.writeMessage(field: 1) { client in
                client.writeString(field: 2, value: bundleId)
                client.writeString(field: 7, value: displayName)
            }
        }
    }

    func testMRPConnectBurstDoesNotLetBackgroundYouTubeOrTVMusicHijackNetflix() async {
        for netflixPlaybackState in [Int64(1), Int64(2)] {
            let expectedState = netflixPlaybackState == 1 ? "Playing" : "Paused"
            let client = AirPlayMRPClient(host: "127.0.0.1", port: 7000)
            let emitted = SendableBox<[NowPlayingInfo]>([])
            await client.setNowPlayingHandler { info in
                emitted.withLock { $0.append(info) }
            }

            // Replay exact captured tvOS initial connect burst:
            // #6  SetNowPlayingClient(Netflix)
            await client.handleMRPProtobuf(makeSetNowPlayingClientProtobuf(bundleId: "com.netflix.Netflix"))
            // #7-8 AirPlay Stopped
            await client.handleMRPProtobuf(makeUpdateClientProtobuf(bundleId: "com.apple.TVAirPlay", displayName: "AirPlay"))
            await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.apple.TVAirPlay", displayName: "AirPlay", playbackState: 3))
            // #10 Placeholder bundle ID in state 2
            await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "$(PRODUCT_BUNDLE_IDENTIFIER)", displayName: "", playbackState: 2))
            // #12-13 Background suspended Fandango in state 2 (no metadata)
            await client.handleMRPProtobuf(makeUpdateClientProtobuf(bundleId: "com.vudu.VuduIosClient", displayName: "Fandango"))
            await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.vudu.VuduIosClient", displayName: "Fandango", playbackState: 2))
            // #24-25 Background suspended YouTube in state 2 (no metadata)
            await client.handleMRPProtobuf(makeUpdateClientProtobuf(bundleId: "com.google.ios.youtube", displayName: "YouTube"))
            await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.google.ios.youtube", displayName: "YouTube", playbackState: 2))
            // #27-28 Active Netflix Playing/Paused (no metadata)
            await client.handleMRPProtobuf(makeUpdateClientProtobuf(bundleId: "com.netflix.Netflix", displayName: "Netflix"))
            await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.netflix.Netflix", displayName: "Netflix", playbackState: netflixPlaybackState))
            // #30-32 TVMusic announces its internal player and Stopped state — must NOT clobber Netflix!
            await client.handleMRPProtobuf(makeUpdateClientProtobuf(bundleId: "com.apple.TVMusic", displayName: "Music"))
            await client.handleMRPProtobuf(makeSetNowPlayingPlayerProtobuf(bundleId: "com.apple.TVMusic", playerId: "Music"))
            await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.apple.TVMusic", displayName: "Music", playbackState: 3))

            let finalSnap = await client.buildNowPlayingSnapshot()
            XCTAssertEqual(finalSnap.appId, "com.netflix.Netflix")
            XCTAssertEqual(finalSnap.appName, "Netflix")
            XCTAssertEqual(finalSnap.deviceState, expectedState)

            // Verify zero transient flicker to YouTube, Fandango, TVMusic, or placeholder bundle during the burst
            let seenApps = Set(emitted.withLock { $0 }.compactMap(\.appId))
            XCTAssertFalse(seenApps.contains("com.google.ios.youtube"), "YouTube flickered during connect burst: \(seenApps)")
            XCTAssertFalse(seenApps.contains("com.vudu.VuduIosClient"), "Fandango flickered during connect burst: \(seenApps)")
            XCTAssertFalse(seenApps.contains("$(PRODUCT_BUNDLE_IDENTIFIER)"), "Placeholder bundle flickered: \(seenApps)")
            XCTAssertFalse(seenApps.contains("com.apple.TVMusic"), "TVMusic flickered during connect burst: \(seenApps)")
        }
    }

    func testMRPHomescreenIdleIgnoresSuspendedBackgroundPausedApps() async {
        let client = AirPlayMRPClient(host: "127.0.0.1", port: 7000)

        // tvOS sets default TVMusic as Now Playing client when idle on Home Screen
        await client.handleMRPProtobuf(makeSetNowPlayingClientProtobuf(bundleId: "com.apple.TVMusic", displayName: "Music"))
        await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.apple.TVMusic", displayName: "Music", playbackState: 3))
        // Suspended background apps still report pbState=2 with no metadata
        await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.google.ios.youtube", displayName: "YouTube", playbackState: 2))
        await client.handleMRPProtobuf(makeSetStateProtobuf(bundleId: "com.vudu.VuduIosClient", displayName: "Fandango", playbackState: 2))

        let snap = await client.buildNowPlayingSnapshot()
        XCTAssertEqual(snap.deviceState, "Idle")
        XCTAssertNil(snap.appId)
    }

    // MARK: - Built-In tvOS Icon Renderer & iOS Responsive Metrics

    func testBuiltInAppleTVIconRendererProducesValidPNGs() {
        let bundles = [
            "com.apple.TVHomeSharing",
            "com.apple.TVSearch",
            "com.apple.TVAppStore",
            "com.apple.TVSettings",
            "com.apple.Sing",
        ]
        for bundleId in bundles {
            let png = AppIconLoader.renderBuiltInIconPNG(for: bundleId)
            XCTAssertNotNil(png, "Expected rendered PNG for \(bundleId)")
            if let png {
                // PNG magic header: 89 50 4E 47
                XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
                XCTAssertGreaterThan(png.count, 1000)
            }
        }
        XCTAssertNil(AppIconLoader.renderBuiltInIconPNG(for: "com.netflix.Netflix"))

        // Direct TV icon LAN guard + iTunes Lookup parser
        let itunesSample = Data(#"{"resultCount":1,"results":[{"artworkUrl100":"https://example.com/100.jpg","artworkUrl512":"https://example.com/512.jpg"}]}"#.utf8)
        XCTAssertEqual(AppIconLoader.parseIconURL(from: itunesSample)?.absoluteString, "https://example.com/512.jpg")
        XCTAssertEqual(AppIconLoader.appleStoreBundleIDs["com.apple.TVWatchList"], "com.apple.tv")
        XCTAssertTrue(AppIconLoader.isLocalNetworkURL("http://192.168.1.50:8060/query/icon/12"))
        XCTAssertTrue(AppIconLoader.isLocalNetworkURL("https://10.0.0.12:3001/icon.png"))
        XCTAssertTrue(AppIconLoader.isLocalNetworkURL("http://172.16.4.20:8080/icon.png"))
        XCTAssertTrue(AppIconLoader.isLocalNetworkURL("http://livingroom.local:8060/query/icon/12"))
        XCTAssertFalse(AppIconLoader.isLocalNetworkURL("https://itunes.apple.com/lookup?bundleId=com.example.app"))
        XCTAssertFalse(AppIconLoader.isLocalNetworkURL("https://example.com/icon.png"))
        XCTAssertFalse(AppIconLoader.isLocalNetworkURL(nil))

        // Auto-scan self-IP and loopback exclusions
        XCTAssertTrue(DeviceDiscovery.isExcludedAutoScanHost("127.0.0.1", localIPs: []))
        XCTAssertTrue(DeviceDiscovery.isExcludedAutoScanHost("192.168.1.42", localIPs: ["192.168.1.42"]))
        XCTAssertFalse(DeviceDiscovery.isExcludedAutoScanHost("192.168.1.50", localIPs: ["192.168.1.42"]))
    }

    func testWatchSyncPayloadRoundTripAndCrownVolumeAccumulator() {
        let snapshot = WatchRemoteSnapshot(
            connectedDeviceId: "atv-living",
            connectedDeviceName: "Living Room TV",
            connectedPlatformBadge: "Apple TV",
            linkedAudioName: "Sonos Arc",
            isDemoMode: false,
            nowPlaying: WatchNowPlayingSummary(
                title: "Dune: Part Two",
                subtitle: "Apple TV",
                appName: "Apple TV",
                stateLabel: "Playing",
                isPlaying: true,
                isActive: false
            ),
            devices: [
                WatchDeviceSummary(
                    id: "atv-living",
                    name: "Living Room TV",
                    platformBadge: "Apple TV",
                    symbolName: "appletv.fill",
                    isAudioDevice: false,
                    isConnected: true,
                    isPaired: true
                ),
                WatchDeviceSummary(
                    id: "sonos-arc",
                    name: "Sonos Arc",
                    platformBadge: "Sonos",
                    symbolName: "homepod.fill",
                    isAudioDevice: true,
                    isConnected: false,
                    isPaired: true
                ),
            ],
            apps: [WatchAppSummary(id: "com.netflix.Netflix", name: "Netflix")],
            updatedAt: 1_767_100_000
        )
        let dict = snapshot.toContextDictionary()
        let decoded = WatchRemoteSnapshot.from(dictionary: dict)
        XCTAssertEqual(decoded, snapshot)

        let cmd = WatchCommandMessage(kind: .command, value: "volume_up")
        XCTAssertEqual(WatchCommandMessage.from(dictionary: cmd.toDictionary()), cmd)

        var crown = WatchCrownStepAccumulator(initialValue: 0, stepThreshold: 1.0)
        XCTAssertEqual(crown.consume(newValue: 0.4), 0)
        XCTAssertEqual(crown.consume(newValue: 1.1), 1)
        XCTAssertEqual(crown.consume(newValue: 1.6), 0)
        XCTAssertEqual(crown.consume(newValue: -0.2), -1)
        // Fast spin is clamped to +3 steps per tick
        XCTAssertEqual(crown.consume(newValue: 12.0), 3)
    }

    func testIOSRemoteLayoutMetricsScaleUpForLargerPhonesAndFitKeyboard() {
        let se = RemoteLayoutMetrics.forIOS(availableWidth: 339, availableHeight: 627)
        let standard = RemoteLayoutMetrics.forIOS(availableWidth: 357, availableHeight: 739)
        let proMax = RemoteLayoutMetrics.forIOS(availableWidth: 404, availableHeight: 836)
        let proMaxKeyboard = RemoteLayoutMetrics.forIOS(availableWidth: 404, availableHeight: 480, hasKeyboardBar: true)

        XCTAssertGreaterThan(standard.clickpadDiameter, se.clickpadDiameter)
        XCTAssertGreaterThan(proMax.clickpadDiameter, standard.clickpadDiameter)
        XCTAssertGreaterThanOrEqual(proMax.clickpadDiameter, 290)
        XCTAssertGreaterThan(proMax.buttonHeight, se.buttonHeight)
        XCTAssertGreaterThan(proMax.nowPlayingArtSize, se.nowPlayingArtSize)
        XCTAssertLessThan(proMaxKeyboard.clickpadDiameter, proMax.clickpadDiameter)
        XCTAssertGreaterThanOrEqual(proMaxKeyboard.clickpadDiameter, 172)
    }

    // MARK: - App Store Compliance, Security & Demo Mode

    func testCredentialStoreExcludesSecretsFromCloudBackup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("danstvremote-backup-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CredentialStore(directory: tempDir)
        let creds = StoredDeviceCredentials(samsungToken: "test-token")
        store.setCredentials(creds, for: "dev-1")

        let credsURL = tempDir.appendingPathComponent("native_credentials.json")
        let values = try credsURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testPrivateLANHostValidationRejectsPublicInternetHosts() {
        XCTAssertTrue(LocalLANTrustDelegate.isPrivateLANHost("192.168.1.50"))
        XCTAssertTrue(LocalLANTrustDelegate.isPrivateLANHost("10.0.0.12"))
        XCTAssertTrue(LocalLANTrustDelegate.isPrivateLANHost("172.16.4.8"))
        XCTAssertTrue(LocalLANTrustDelegate.isPrivateLANHost("172.31.255.1"))
        XCTAssertTrue(LocalLANTrustDelegate.isPrivateLANHost("Living-Room.local"))
        XCTAssertTrue(LocalLANTrustDelegate.isPrivateLANHost("127.0.0.1"))

        XCTAssertFalse(LocalLANTrustDelegate.isPrivateLANHost("172.32.0.1"))
        XCTAssertFalse(LocalLANTrustDelegate.isPrivateLANHost("8.8.8.8"))
        XCTAssertFalse(LocalLANTrustDelegate.isPrivateLANHost("example.com"))
        XCTAssertFalse(LocalLANTrustDelegate.isPrivateLANHost("1.1.1.1"))
    }

    func testPrivacyManifestDeclaresRequiredReasonAPIs() throws {
        let manifestURL = Bundle(for: AppIconLoader.self).url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
        XCTAssertNotNil(manifestURL, "PrivacyInfo.xcprivacy must be bundled in the app target")
        guard let manifestURL else { return }
        let data = try Data(contentsOf: manifestURL)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        XCTAssertEqual(plist?["NSPrivacyTracking"] as? Bool, false)
        let accessed = plist?["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []
        let types = Set(accessed.compactMap { $0["NSPrivacyAccessedAPIType"] as? String })
        XCTAssertTrue(types.contains("NSPrivacyAccessedAPICategoryUserDefaults"))
        XCTAssertTrue(types.contains("NSPrivacyAccessedAPICategorySystemBootTime"))
    }

    @MainActor
    func testDemoTVModeSupportsPlaybackControlsAndCleanDisconnect() async {
        let controller = RemoteController()
        await controller.connectDemoTV()

        XCTAssertTrue(controller.isDemoMode)
        XCTAssertEqual(controller.connectedDevice?.id, RemoteController.demoDeviceId)
        XCTAssertEqual(controller.nowPlaying?.deviceState, "Playing")
        XCTAssertTrue(controller.currentCapabilities.contains(.extendedControls))
        XCTAssertFalse(controller.apps.isEmpty)

        controller.sendCommand("play_pause")
        XCTAssertEqual(controller.nowPlaying?.deviceState, "Paused")

        controller.seek(to: 900)
        XCTAssertEqual(controller.nowPlaying?.position, 900)

        controller.launchApp(TVApp(id: "com.netflix.Netflix", name: "Netflix"))
        XCTAssertEqual(controller.nowPlaying?.appName, "Netflix")
        XCTAssertEqual(controller.nowPlaying?.deviceState, "Playing")

        await controller.disconnect()
        XCTAssertFalse(controller.isDemoMode)
        XCTAssertNil(controller.connectedDevice)
        XCTAssertNil(controller.nowPlaying)
    }

    func testDeviceDiscoveryFiltersNonAppleTVAirPlayModels() {
        XCTAssertFalse(DeviceDiscovery.isExcludedNonAppleTVModel("AppleTV14,1"))
        XCTAssertFalse(DeviceDiscovery.isExcludedNonAppleTVModel("AppleTV11,1"))
        XCTAssertFalse(DeviceDiscovery.isExcludedNonAppleTVModel(""))

        XCTAssertTrue(DeviceDiscovery.isExcludedNonAppleTVModel("Mac14,5"))
        XCTAssertTrue(DeviceDiscovery.isExcludedNonAppleTVModel("MacBookPro18,2"))
        XCTAssertTrue(DeviceDiscovery.isExcludedNonAppleTVModel("iMac21,1"))
        XCTAssertTrue(DeviceDiscovery.isExcludedNonAppleTVModel("iPhone17,2"))
        XCTAssertTrue(DeviceDiscovery.isExcludedNonAppleTVModel("iPad14,3"))
        XCTAssertTrue(DeviceDiscovery.isExcludedNonAppleTVModel("AudioAccessory6,1"))
    }

    func testNetworkNameSanitizationFiltersRedactedAndGenericDomains() {
        XCTAssertNil(DeviceDiscovery.sanitizeNetworkNameCandidate(nil))
        XCTAssertNil(DeviceDiscovery.sanitizeNetworkNameCandidate("  "))
        XCTAssertNil(DeviceDiscovery.sanitizeNetworkNameCandidate("<redacted>"))
        XCTAssertEqual(DeviceDiscovery.sanitizeNetworkNameCandidate("OfficeWiFi"), "OfficeWiFi")

        XCTAssertNil(DeviceDiscovery.sanitizeDNSDomainCandidate("local"))
        XCTAssertNil(DeviceDiscovery.sanitizeDNSDomainCandidate("home.arpa."))
        XCTAssertNil(DeviceDiscovery.sanitizeDNSDomainCandidate("attlocal.net"))
        XCTAssertNil(DeviceDiscovery.sanitizeDNSDomainCandidate("hsd1.example.comcast.net"))
        XCTAssertEqual(DeviceDiscovery.sanitizeDNSDomainCandidate("Studio.lan"), "Studio")
        XCTAssertEqual(DeviceDiscovery.sanitizeDNSDomainCandidate("campus.local."), "campus")
        XCTAssertEqual(DeviceDiscovery.sanitizeDNSDomainCandidate("office.internal"), "office")
    }

    func testTVDeviceGroupSubnetGroupingSortingAndCustomRenamePersistence() throws {
        XCTAssertEqual(TVDeviceGroup.subnetKey(forAddress: "192.168.1.42"), "192.168.1")
        XCTAssertEqual(TVDeviceGroup.subnetKey(forAddress: "10.0.2.15"), "10.0.2")
        XCTAssertEqual(TVDeviceGroup.subnetKey(forAddress: "livingroom.local"), TVDeviceGroup.otherSubnetKey)
        XCTAssertEqual(TVDeviceGroup.subnetKey(forAddress: "999.1.1.1"), TVDeviceGroup.otherSubnetKey)

        let devA = TVDevice(id: "a", name: "Roku Den", address: "10.0.2.11", platform: .roku, model: "Roku Ultra", os: "Roku OS 16")
        let devB = TVDevice(id: "b", name: "Alpha TV", address: "10.0.2.25", platform: .lg, model: "LG OLED", os: "webOS")
        let devC = TVDevice(id: "c", name: "Living Room", address: "192.168.1.20", platform: .appleTV, model: "Apple TV 4K", os: "tvOS 18")
        let devD = TVDevice(id: "d", name: "Host TV", address: "studio-tv.local", platform: .samsung, model: "Q60", os: "Tizen")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DansTVRemoteGroupTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CredentialStore(directory: tempDir)
        store.recordDetectedNetworkName("Studio Wi-Fi", forSubnet: "10.0.2")
        store.setCustomGroupName("Home Theater", forSubnet: "192.168.1")

        // Verify disk persistence across fresh CredentialStore load
        let reloaded = CredentialStore(directory: tempDir)
        XCTAssertEqual(reloaded.detectedNetworkName(forSubnet: "10.0.2"), "Studio Wi-Fi")
        XCTAssertEqual(reloaded.customGroupName(forSubnet: "192.168.1"), "Home Theater")

        let groups = TVDeviceGroup.groupDevices(
            [devA, devB, devC, devD],
            activeSubnets: ["10.0.2"],
            customNames: reloaded.groupMetadata.customNames,
            detectedNetworkNames: reloaded.groupMetadata.detectedNetworkNames
        )

        XCTAssertEqual(groups.map(\.id), ["10.0.2", "192.168.1", TVDeviceGroup.otherSubnetKey])
        XCTAssertEqual(groups[0].name, "Studio Wi-Fi")
        XCTAssertTrue(groups[0].isCurrentNetwork)
        XCTAssertFalse(groups[0].isCustomName)
        XCTAssertEqual(groups[0].devices.map(\.name), ["Alpha TV", "Roku Den"])

        XCTAssertEqual(groups[1].name, "Home Theater")
        XCTAssertEqual(groups[1].defaultName, "192.168.1.x Network")
        XCTAssertTrue(groups[1].isCustomName)
        XCTAssertFalse(groups[1].isCurrentNetwork)

        XCTAssertEqual(groups[2].name, "Other Devices")
        XCTAssertEqual(groups[2].subnetLabel, "Other")

        // Clearing custom name restores default name
        reloaded.setCustomGroupName("   ", forSubnet: "192.168.1")
        XCTAssertNil(reloaded.customGroupName(forSubnet: "192.168.1"))
    }

    func testCustomDeviceNamePersistenceAndReset() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DansTVRemoteDeviceNameTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CredentialStore(directory: tempDir)
        store.setCustomDeviceName("  Basement Cinema  ", for: "roku-1")

        let reloaded = CredentialStore(directory: tempDir)
        XCTAssertEqual(reloaded.customDeviceName(for: "roku-1"), "Basement Cinema")

        let device = TVDevice(
            id: "roku-1",
            name: reloaded.customDeviceName(for: "roku-1") ?? "Roku Ultra",
            discoveredName: "Roku Ultra",
            isCustomName: reloaded.customDeviceName(for: "roku-1") != nil,
            address: "192.168.1.44",
            platform: .roku,
            model: "Roku Ultra",
            os: "Roku OS 16"
        )
        XCTAssertEqual(device.name, "Basement Cinema")
        XCTAssertEqual(device.originalName, "Roku Ultra")
        XCTAssertTrue(device.isCustomName)

        // Clearing custom name restores default discovered name
        reloaded.setCustomDeviceName("   ", for: "roku-1")
        let afterReset = CredentialStore(directory: tempDir)
        XCTAssertNil(afterReset.customDeviceName(for: "roku-1"))
    }

    func testHiddenDevicePersistenceForgetAndUnhideAll() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DansTVRemoteHiddenTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CredentialStore(directory: tempDir)
        let cached = CachedTVDevice(
            deviceId: "firetv-adb-192.168.1.99",
            name: "Fire TV (192.168.1.99)",
            host: "192.168.1.99",
            platform: .fireTV,
            model: "Fire TV (ADB)",
            os: "Fire OS",
            companionPort: 0,
            airplayPort: 0,
            servicePort: 8080,
            macAddress: nil,
            adbAvailable: true
        )
        store.rememberDevice(cached)
        var creds = StoredDeviceCredentials()
        creds.platform = .fireTV
        store.setCredentials(creds, for: cached.deviceId)
        XCTAssertEqual(store.cachedPairedDevices().count, 1)

        store.hideDevice(cached.deviceId)
        XCTAssertTrue(store.isDeviceHidden(cached.deviceId))
        XCTAssertTrue(store.cachedPairedDevices().isEmpty)

        // Verify persistence across reload
        let reloaded = CredentialStore(directory: tempDir)
        XCTAssertTrue(reloaded.isDeviceHidden(cached.deviceId))
        XCTAssertTrue(reloaded.cachedPairedDevices().isEmpty)

        // Forget removes cached entry and prunes unused host
        reloaded.forgetCachedDevice(cached.deviceId)
        XCTAssertNil(reloaded.cachedDevicesById[cached.deviceId])
        XCTAssertFalse(reloaded.knownHosts.contains("192.168.1.99"))

        // Unhide all clears hidden list and persists
        reloaded.unhideAllDevices()
        let afterUnhide = CredentialStore(directory: tempDir)
        XCTAssertTrue(afterUnhide.hiddenDeviceIds.isEmpty)
        XCTAssertFalse(afterUnhide.isDeviceHidden(cached.deviceId))
    }

    #if os(macOS)
    @MainActor
    func testSparkleUpdaterConfigurationAndNumericBuildVersions() throws {
        XCTAssertEqual(UpdateController.numericBuildVersion(from: "1.7.0"), "10700")
        XCTAssertEqual(UpdateController.numericBuildVersion(from: "v1.8.2"), "10802")
        XCTAssertEqual(UpdateController.numericBuildVersion(from: "2.0.0"), "20000")
        XCTAssertEqual(UpdateController.numericBuildVersion(from: "1.7.0-beta1"), "10700")

        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(
            info["SUFeedURL"] as? String,
            "https://github.com/americandigitalservices/app.TVRemote/releases/latest/download/appcast.xml"
        )
        let pubKey = try XCTUnwrap(info["SUPublicEDKey"] as? String)
        XCTAssertFalse(pubKey.isEmpty)
        XCTAssertEqual(Data(base64Encoded: pubKey)?.count, 32)
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info["SUScheduledCheckInterval"] as? Int, 86400)
    }
    #endif

    func testAppInfoMetadataPointsToPublicGitHubRepo() {
        XCTAssertEqual(AppInfoMetadata.appName, "Dan's TV Remote")
        XCTAssertEqual(
            AppInfoMetadata.githubURL.absoluteString,
            "https://github.com/americandigitalservices/app.TVRemote"
        )
        XCTAssertEqual(
            AppInfoMetadata.releasesURL.absoluteString,
            "https://github.com/americandigitalservices/app.TVRemote/releases"
        )
        XCTAssertEqual(AppInfoMetadata.supportedBrandNames.count, 19)
        XCTAssertTrue(AppInfoMetadata.versionSummary.hasPrefix("Version "))
    }
}
