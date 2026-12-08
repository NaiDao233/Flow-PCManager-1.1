using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace HwShareX.Core;

public sealed class DiscoveredPeer
{
    public string Udid { get; set; } = "";
    public string Name { get; set; } = "";
    public string Host { get; set; } = "";
    public int Port { get; set; } = 5684;
    public int DeviceType { get; set; }
    public string DeviceKind => DeviceType switch
    {
        14 => "Phone",
        17 => "Tablet",
        12 => "PC",
        _ => "Device"
    };
    public long CapabilityBits { get; set; }
    public bool AcceptsShare => (CapabilityBits & CoapDiscoveryService.ShareCapabilityBit) != 0;
    public bool SupportsMultiChannel { get; set; }
    public int MaxChannels { get; set; } = 1;
    public DateTimeOffset LastSeen { get; set; } = DateTimeOffset.UtcNow;
}

/// <summary>
/// Clean-room OpenHarmony NStackX CoAP UDP 5684 LAN Discovery service.
/// Dynamically enumerates physical subnets every 900ms, sends per-subnet directed broadcasts
/// (matching wlanIp == localIp), drops VPN/TUN/VM virtual adapters and reflected self-broadcasts,
/// and tracks online state with fast expiry.
/// </summary>
public sealed class CoapDiscoveryService : IDisposable
{
    public const int DefaultPort = 5684;
    public const long ShareCapabilityBit = 256;
    public const long LocalCapabilityBits = 455;
    public const int DeviceTypePc = 12;

    private readonly TrustStore _store;
    private readonly int _port;
    private readonly Dictionary<string, DiscoveredPeer> _peers = new(StringComparer.OrdinalIgnoreCase);
    private readonly object _peerLock = new();
    private UdpClient? _udp;
    private CancellationTokenSource? _cts;
    private Task? _recvTask;
    private Task? _bcastTask;
    private readonly ManualResetEventSlim _scanNow = new(false);

    public event Action<IReadOnlyList<DiscoveredPeer>>? PeersChanged;

    public CoapDiscoveryService(TrustStore store, int port = DefaultPort)
    {
        _store = store;
        _port = port;
    }

    public IReadOnlyList<DiscoveredPeer> GetOnlinePeers()
    {
        var now = DateTimeOffset.UtcNow;
        lock (_peerLock)
        {
            return _peers.Values
                .Where(p => p.AcceptsShare && (now - p.LastSeen).TotalSeconds <= 6.0)
                .OrderByDescending(p => _store.IsTrusted(p.Udid))
                .ThenBy(p => p.Name, StringComparer.OrdinalIgnoreCase)
                .ToList();
        }
    }

    public void TriggerImmediateScan() => _scanNow.Set();

    public void Start()
    {
        if (_cts != null) return;
        _cts = new CancellationTokenSource();

        var sock = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        sock.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        sock.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.Broadcast, true);
        sock.Bind(new IPEndPoint(IPAddress.Any, _port));
        _udp = new UdpClient { Client = sock };

        _recvTask = Task.Run(() => ReceiveLoopAsync(_cts.Token));
        _bcastTask = Task.Run(() => BroadcastLoopAsync(_cts.Token));
        _store.Log($"CoAP discovery started on 0.0.0.0:{_port}");
    }

    public void Stop()
    {
        _cts?.Cancel();
        try { _udp?.Close(); } catch { }
        try { _udp?.Dispose(); } catch { }
        _udp = null;
        _cts?.Dispose();
        _cts = null;
    }

    public void Dispose() => Stop();

    public static byte[] BuildCoapDiscoverPacket(
        string localIp, int tcpPort, string udid, string deviceName, int maxChannels, bool announceMode)
    {
        ushort seq = (ushort)RandomNumberGenerator.GetInt32(1, 65535);
        string devIdJson = JsonSerializer.Serialize(new { UDID = udid });
        string summaryHex = Convert.ToHexString(SHA1.HashData(Encoding.UTF8.GetBytes(udid)));
        string safeName = deviceName.Length > 60 ? deviceName[..60] : deviceName;

        string extData = announceMode
            ? $"summary:{summaryHex},nbVer:9,OH:1,icon:1,abl:31,rssi:-58,hwxCh:{maxChannels}"
            : $"osType:2,nbVer:9,rssi:-58,abl:8,hwxCh:{maxChannels}";

        var payloadObj = new Dictionary<string, object>
        {
            ["deviceId"] = devIdJson,
            ["devicename"] = safeName,
            ["type"] = DeviceTypePc,
            ["hicomversion"] = "",
            ["mode"] = announceMode ? 1 : 10,
            ["deviceHash"] = "",
            ["serviceData"] = $"port:{tcpPort},",
            ["extendServiceData"] = extData,
            ["wlanIp"] = localIp,
            ["capabilityBitmap"] = new[] { LocalCapabilityBits },
            ["bType"] = 5,
            ["seqNo"] = seq,
            ["coapUri"] = $"coap://{localIp}/device_discover"
        };
        byte[] jsonBytes = JsonSerializer.SerializeToUtf8Bytes(payloadObj);

        // RFC 7252 CoAP NON/CON POST to Uri-Path "device_discover"
        using var ms = new MemoryStream(48 + jsonBytes.Length);
        if (announceMode)
        {
            ms.WriteByte(0x50); // Ver=1, Type=NON(1), TKL=0
            ms.WriteByte(0x02); // Code=0.02 POST
            ms.WriteByte((byte)(seq >> 8));
            ms.WriteByte((byte)(seq & 0xFF));
            WriteCoapOption(ms, 3, Encoding.ASCII.GetBytes(localIp));   // Uri-Host (3)
            WriteCoapOption(ms, 8, Encoding.ASCII.GetBytes("device_discover")); // Uri-Path (11 = 3+8)
        }
        else
        {
            // RFC 7252: Ver=1, Type=CON(0), TKL=2 -> 0x42, Code=0.02 POST, 2B MsgId + 2B Token
            byte[] msgIdAndToken = RandomNumberGenerator.GetBytes(4);
            ms.WriteByte(0x42);
            ms.WriteByte(0x02);
            ms.Write(msgIdAndToken);
            ms.WriteByte(0xBD);
            ms.WriteByte(0x02);
            ms.Write(Encoding.ASCII.GetBytes("device_discover"));
            ms.WriteByte(0x11);
            ms.WriteByte(0x32); // Content-Format application/json (50)
        }
        ms.WriteByte(0xFF); // CoAP payload marker
        ms.Write(jsonBytes);
        return ms.ToArray();
    }

    private static void WriteCoapOption(MemoryStream ms, int delta, byte[] value)
    {
        if (value.Length < 13)
        {
            ms.WriteByte((byte)((delta << 4) | value.Length));
        }
        else
        {
            ms.WriteByte((byte)((delta << 4) | 13));
            ms.WriteByte((byte)(value.Length - 13));
        }
        ms.Write(value);
    }

    public static DiscoveredPeer? TryParseDiscoverPacket(ReadOnlySpan<byte> packet, IPAddress sourceIp)
    {
        int marker = packet.IndexOf((byte)0xFF);
        if (marker < 4 || marker + 2 >= packet.Length) return null;

        // Verify Uri-Path "device_discover" appears in header
        var headerText = Encoding.ASCII.GetString(packet[..marker]);
        if (!headerText.Contains("device_discover", StringComparison.Ordinal)) return null;

        var jsonSpan = packet[(marker + 1)..];
        try
        {
            using var doc = JsonDocument.Parse(jsonSpan.ToArray());
            var root = doc.RootElement;

            string udid = "";
            if (root.TryGetProperty("deviceId", out var devIdEl))
            {
                var rawDevId = devIdEl.GetString() ?? "";
                if (rawDevId.StartsWith('{'))
                {
                    using var inner = JsonDocument.Parse(rawDevId);
                    if (inner.RootElement.TryGetProperty("UDID", out var u))
                        udid = u.GetString() ?? "";
                }
                else
                {
                    udid = rawDevId;
                }
            }
            if (string.IsNullOrWhiteSpace(udid)) return null;

            string name = root.TryGetProperty("devicename", out var dn) ? (dn.GetString() ?? "Unknown") : "Unknown";
            int type = root.TryGetProperty("type", out var tp) && tp.TryGetInt32(out var tv) ? tv : 0;

            int port = DefaultPort;
            if (root.TryGetProperty("serviceData", out var sdEl))
            {
                var sd = sdEl.GetString() ?? "";
                var idx = sd.IndexOf("port:", StringComparison.OrdinalIgnoreCase);
                if (idx >= 0)
                {
                    var rest = sd[(idx + 5)..];
                    var comma = rest.IndexOf(',');
                    var pstr = comma >= 0 ? rest[..comma] : rest;
                    if (int.TryParse(pstr.Trim(), out var pv) && pv > 0 && pv <= 65535) port = pv;
                }
            }

            long cap = 0;
            if (root.TryGetProperty("capabilityBitmap", out var cbEl) &&
                cbEl.ValueKind == JsonValueKind.Array && cbEl.GetArrayLength() > 0)
            {
                cbEl[0].TryGetInt64(out cap);
            }

            bool multiCh = false;
            int maxCh = 1;
            if (root.TryGetProperty("extendServiceData", out var extEl))
            {
                var ext = extEl.GetString() ?? "";
                var hwxIdx = ext.IndexOf("hwxCh:", StringComparison.OrdinalIgnoreCase);
                if (hwxIdx >= 0)
                {
                    var rest = ext[(hwxIdx + 6)..];
                    var comma = rest.IndexOf(',');
                    var numStr = comma >= 0 ? rest[..comma] : rest;
                    if (int.TryParse(numStr.Trim(), out var ch) && ch > 1)
                    {
                        multiCh = true;
                        maxCh = Math.Clamp(ch, 1, 8);
                    }
                }
            }

            string host = sourceIp.ToString();
            if (root.TryGetProperty("wlanIp", out var wipEl))
            {
                var wip = wipEl.GetString();
                if (!string.IsNullOrWhiteSpace(wip) && IPAddress.TryParse(wip, out var parsed) &&
                    parsed.Equals(sourceIp))
                {
                    host = wip;
                }
            }

            return new DiscoveredPeer
            {
                Udid = udid,
                Name = name,
                Host = host,
                Port = port,
                DeviceType = type,
                CapabilityBits = cap,
                SupportsMultiChannel = multiCh,
                MaxChannels = maxCh,
                LastSeen = DateTimeOffset.UtcNow
            };
        }
        catch
        {
            return null;
        }
    }

    private async Task BroadcastLoopAsync(CancellationToken ct)
    {
        bool toggle = true;
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var subnets = NetworkFilter.GetActivePhysicalSubnets();
                foreach (var sub in subnets)
                {
                    var pkt = BuildCoapDiscoverPacket(
                        sub.LocalIp.ToString(),
                        _store.Config.Port,
                        _store.Config.LocalUdid,
                        _store.Config.DeviceName,
                        _store.Config.MaxParallelChannels,
                        toggle);
                    try
                    {
                        await _udp!.SendAsync(pkt, new IPEndPoint(sub.BroadcastIp, _port), ct);
                    }
                    catch { }
                }
                toggle = !toggle;
                PruneExpiredPeers();
            }
            catch (OperationCanceledException) { break; }
            catch { }

            try
            {
                for (int waited = 0; waited < 900 && !ct.IsCancellationRequested; waited += 100)
                {
                    if (_scanNow.IsSet) { _scanNow.Reset(); break; }
                    await Task.Delay(100, ct);
                }
            }
            catch (OperationCanceledException) { break; }
        }
    }

    private async Task ReceiveLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var res = await _udp!.ReceiveAsync(ct);
                var subnets = NetworkFilter.GetActivePhysicalSubnets();
                if (!NetworkFilter.IsFromLocalSubnet(res.RemoteEndPoint.Address, subnets)) continue;

                var peer = TryParseDiscoverPacket(res.Buffer, res.RemoteEndPoint.Address);
                if (peer == null) continue;
                if (peer.Udid.Equals(_store.Config.LocalUdid, StringComparison.OrdinalIgnoreCase)) continue;

                if (_store.Config.EnableTraceHex)
                {
                    _store.Log($"COAP RX from {res.RemoteEndPoint}: udid={peer.Udid[..Math.Min(12, peer.Udid.Length)]} name={peer.Name} cap={peer.CapabilityBits} port={peer.Port} len={res.Buffer.Length}");
                }

                UpsertPeer(peer);
            }
            catch (OperationCanceledException) { break; }
            catch (ObjectDisposedException) { break; }
            catch { }
        }
    }

    public void UpsertPeer(DiscoveredPeer peer)
    {
        bool changed = false;
        var now = DateTimeOffset.UtcNow;
        lock (_peerLock)
        {
            if (_peers.TryGetValue(peer.Udid, out var old))
            {
                // HarmonyOS 5/6/7 alternates broadcast cap:[448] (bit 256 set) and unicast cap:[192] (bit 256 clear).
                // OR-merge capabilities while the peer is still fresh so phones stay stably visible.
                if ((now - old.LastSeen).TotalSeconds <= 6.0)
                {
                    peer.CapabilityBits |= old.CapabilityBits;
                    if (old.SupportsMultiChannel && !peer.SupportsMultiChannel)
                    {
                        peer.SupportsMultiChannel = true;
                        peer.MaxChannels = Math.Max(peer.MaxChannels, old.MaxChannels);
                    }
                    if (old.Port != DefaultPort && peer.Port == DefaultPort)
                        peer.Port = old.Port;
                }
                if (old.Name != peer.Name || old.Host != peer.Host ||
                    old.Port != peer.Port || old.AcceptsShare != peer.AcceptsShare)
                {
                    changed = true;
                }
            }
            else
            {
                changed = true;
            }
            _peers[peer.Udid] = peer;
        }
        if (changed) NotifyPeersChanged();
    }

    private void PruneExpiredPeers()
    {
        var now = DateTimeOffset.UtcNow;
        bool changed = false;
        lock (_peerLock)
        {
            var expired = _peers.Where(kv => (now - kv.Value.LastSeen).TotalSeconds > 6.0).Select(kv => kv.Key).ToList();
            foreach (var k in expired)
            {
                _peers.Remove(k);
                changed = true;
            }
        }
        if (changed) NotifyPeersChanged();
    }

    private void NotifyPeersChanged()
    {
        try { PeersChanged?.Invoke(GetOnlinePeers()); } catch { }
    }
}
