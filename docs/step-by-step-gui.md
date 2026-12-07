# Step-by-step build (GUI)

Use this when you build or review in the web UI. The CLI equivalents are in [`../configs/`](../configs/). Values come from [`../worksheets/tunnel-worksheet.csv`](../worksheets/tunnel-worksheet.csv).

---

## A. FortiGate branch → Palo Alto HQ (FortiOS 7.2/7.4)

### A1. Address objects
1. **Policy & Objects → Addresses → Create New → Address**
   - `SITE-B_LAN`: Subnet `192.168.50.0/24`, Interface: any
   - `SITE-A_LAN` `10.10.0.0/24`, `SITE-A_SERVERS` `10.20.0.0/21`, `SITE-A_GP_POOL` `10.99.1.0/24`
2. **Create New → Address Group** `SITE-A_REMOTE` = the three HQ objects. (The GP pool is the one people forget.)

### A2. IPsec tunnel
3. **VPN → IPsec Tunnels → Create New → IPsec Tunnel**
   - Name `VPN-SITE-A`, Template type **Custom** → Next
4. **Network:** IP Version IPv4, Remote Gateway **Static IP Address** = HQ public IP, Interface **wan1**, NAT Traversal **Enable**, Dead Peer Detection **On Idle**.
5. **Authentication:** Method **Pre-shared Key** (from the vault), IKE Version **2**.
6. **Phase 1 Proposal:** delete the defaults, add **AES256 / SHA256**, Diffie-Hellman group **14**, Key Lifetime **28800**.
7. **Phase 2 Selectors:** create one selector per HQ subnet so they mirror the Palo Alto proxy-IDs exactly:

| Name | Local Address | Remote Address |
|---|---|---|
| p2-lan | 192.168.50.0/24 | 10.10.0.0/24 |
| p2-srv | 192.168.50.0/24 | 10.20.0.0/21 |
| p2-gp | 192.168.50.0/24 | 10.99.1.0/24 |

   For each selector: **Advanced** → AES256/SHA256, **Enable PFS** with DH 14, Key Lifetime **3600** s (match the Palo Alto IPsec crypto profile), **Auto-negotiate** ✔.
8. **OK.** The tunnel shows as down until the HQ side is built.

### A3. Routes
9. **Network → Static Routes → Create New:** Destination **Named Address** `SITE-A_REMOTE`, Interface `VPN-SITE-A`.
10. **Create New** again: same destination, **Blackhole** enabled, Administrative Distance **254**. This stops traffic leaking to the internet when the tunnel is down.

### A4. Firewall policies
11. **Policy & Objects → Firewall Policy → Create New** (two policies):
    - `LAN-to-SITE-A`: Incoming **internal**, Outgoing **VPN-SITE-A**, Source `SITE-B_LAN`, Destination `SITE-A_REMOTE`, Service ALL, **NAT off**
    - `SITE-A-to-LAN`: the reverse direction, **NAT off**

---

## B. Palo Alto HQ → FortiGate branch (PAN-OS 10.2/11.x)

### B1. Crypto profiles
1. **Network → Network Profiles → IKE Crypto → Add** `IKE-AES256-SHA256-DH14`: DH group14, Authentication sha256, Encryption aes-256-cbc, Key Lifetime 8 hours.
2. **IPSec Crypto → Add** `IPSEC-AES256-SHA256-DH14`: ESP, Encryption aes-256-cbc, Authentication sha256, DH Group group14, Lifetime 1 hour.

### B2. Tunnel interface
3. **Network → Interfaces → Tunnel → Add:** `tunnel.20` (a number not used elsewhere), Virtual Router **default**, Security Zone **VPN** (create the zone if needed).

### B3. IKE gateway
4. **Network → Network Profiles → IKE Gateways → Add** `GW-SITE-B`
   - Version **IKEv2 only mode**, Address Type IPv4
   - Interface: the WAN interface (e.g. ethernet1/1), Local IP: the WAN IP
   - Peer IP Address Type **IP**, Peer Address = branch public IP
   - Authentication **Pre-Shared Key** (the same as the branch)
   - **Advanced Options → IKEv2:** IKE Crypto Profile `IKE-AES256-SHA256-DH14`, Liveness Check enabled

### B4. IPsec tunnel and proxy-IDs
5. **Network → IPSec Tunnels → Add** `TUN-SITE-B`: Tunnel Interface `tunnel.20`, Type Auto Key, IKE Gateway `GW-SITE-B`, IPSec Crypto Profile `IPSEC-AES256-SHA256-DH14`.
6. **Proxy IDs** tab → add one entry per FortiGate selector (local and remote are the reverse of the FortiGate):

| Proxy ID | Local | Remote | Protocol |
|---|---|---|---|
| PID-LAN | 10.10.0.0/24 | 192.168.50.0/24 | Any |
| PID-SRV | 10.20.0.0/21 | 192.168.50.0/24 | Any |
| PID-GP | 10.99.1.0/24 | 192.168.50.0/24 | Any |

### B5. Route and policies
7. **Network → Virtual Routers → default → Static Routes → Add:** Destination `192.168.50.0/24`, Interface `tunnel.20`, Next Hop **None**.
8. **Policies → Security → Add:** Trust → VPN, VPN → Trust, **and GP zone → VPN** for remote-access users.
9. **Network → GlobalProtect → Gateways → (gateway) → Agent → Client Settings → (config) → Split Tunnel:** add `192.168.50.0/24` if it isn't covered already.
10. **Commit.** Then **Network → IPSec Tunnels**: the status turns green once the branch initiates.

---

## C. AWS side (Site-to-Site VPN with BGP)

1. **VPC → Customer gateways → Create:** BGP ASN = branch ASN (e.g. 65010), IP address = branch public IP.
2. **Target gateway:** an existing **Virtual private gateway** attached to the VPC, or a **Transit gateway**.
3. **VPC → Site-to-Site VPN connections → Create**
   - Target gateway type: VGW or TGW; Customer gateway: the one above
   - Routing options: **Dynamic (requires BGP)**
   - Tunnel options: set inside CIDRs yourself (169.254.x.x/30, unique across all connections) or let AWS choose; pre-shared keys from the vault
   - **Advanced tunnel options:** restrict Phase 1/2 to AES256/SHA2-256/DH 14+ if both sides support it; keep **Startup action = Start** if the branch shouldn't have to initiate
4. **Download configuration:** vendor **Fortinet**, platform **FortiGate**, matching software version. Use it to fill in [`../configs/fortigate-to-aws-bgp.conf`](../configs/fortigate-to-aws-bgp.conf).
5. **Route propagation:** VPC route tables → Route propagation → enable for the VGW (or TGW route table association/propagation).
6. **Security groups / NACLs:** allow the branch and HQ prefixes to the workloads.

---

## D. Commit order (so the tunnel comes up cleanly)
1. Both sides' objects, crypto profiles, routes and policies built, but the tunnel **disabled on one side**.
2. Compare both configs against the worksheet, line by line.
3. Enable the tunnel; watch IKE from the initiator side ([`troubleshooting.md`](troubleshooting.md)).
4. Run the test matrix in the README §5.
