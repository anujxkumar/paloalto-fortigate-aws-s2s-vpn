# Multi-site site-to-site VPN: Palo Alto ↔ FortiGate ↔ AWS

> **Use this when:** you're adding a FortiGate branch to an estate where HQ runs Palo Alto and workloads sit in AWS, and every site must reach every other site and the VPC.
> **Platforms:** PAN-OS 10.x/11.x, FortiOS 7.x, AWS Site-to-Site VPN (VGW or TGW)  ·  **Effort:** 6–10 h per site  ·  **Risk:** Medium

> [!NOTE]
> **In plain words:** This connects three offices (one with a Palo Alto firewall, two with FortiGates) and an AWS cloud network, so every site can reach every other site and the cloud over encrypted tunnels, with routes shared automatically with AWS.
>
> **Who it helps:** Teams with a mix of firewall brands and workloads in AWS.  
> **What you end up with:** Every site connected to every other site and to AWS, with routing that works.  
> **Real-world size:** 6–10 hours per site.

Config templates in this folder:
- [`fortigate-to-paloalto.conf`](configs/fortigate-to-paloalto.conf): FortiGate side of the PAN tunnel
- [`paloalto-to-fortigate.set`](configs/paloalto-to-fortigate.set): Palo Alto side, as `set` commands
- [`fortigate-to-aws-bgp.conf`](configs/fortigate-to-aws-bgp.conf): two AWS tunnels with BGP

## Contents
- [Repository contents](#repository-contents)
- [1. Overview & scope](#1-overview--scope)
- [2. Review / discovery](#2-review--discovery)
- [3. Planning](#3-planning)
- [4. Deployment / configuration](#4-deployment--configuration)
- [5. Validation & testing](#5-validation--testing)
- [6. Rollback](#6-rollback)
- [7. Findings & exceptions](#7-findings--exceptions)
- [8. Lessons learned](#8-lessons-learned)
- [References](#references)

## Repository contents
| Path | What it is |
|---|---|
| [`configs/`](configs/) | FortiGate → Palo Alto, Palo Alto → FortiGate (`set` commands), FortiGate → AWS with BGP |
| [`docs/step-by-step-gui.md`](docs/step-by-step-gui.md) | Click-by-click build in the FortiGate GUI, Palo Alto GUI and AWS console |
| [`docs/troubleshooting.md`](docs/troubleshooting.md) | Decision tree by symptom, with the exact commands and what the output means |
| [`worksheets/tunnel-worksheet.csv`](worksheets/tunnel-worksheet.csv) | Per-tunnel planning sheet (fill before configuring either side) |
| [`scripts/fortigate-vpn-state.txt`](scripts/fortigate-vpn-state.txt), [`scripts/paloalto-vpn-state.txt`](scripts/paloalto-vpn-state.txt) | Pre/post-change state capture commands for FortiGate and Palo Alto |
| [`scripts/aws-vpn-status.sh`](scripts/aws-vpn-status.sh), [`scripts/Get-AwsVpnStatus.ps1`](scripts/Get-AwsVpnStatus.ps1) | AWS tunnel status and BGP route counts (AWS CLI / PowerShell) |

---

## 1. Overview & scope

**End state**

```mermaid
flowchart LR
  PA["SITE-A HQ<br/>Palo Alto<br/>10.10.0.0/24, 10.20.0.0/21<br/>GP pool 10.99.1.0/24"]
  FB["SITE-B<br/>FortiGate<br/>192.168.50.0/24"]
  FC["SITE-C<br/>FortiGate<br/>192.168.60.0/24"]
  AWS[("AWS VPC<br/>172.31.0.0/16")]
  PA <-->|IPsec, static| FB
  PA <-->|IPsec, static| FC
  FB <-->|IPsec, static| FC
  PA <-->|2× IPsec + BGP| AWS
  FB <-->|2× IPsec + BGP| AWS
  FC <-->|2× IPsec + BGP| AWS
```

**In scope:** IPsec phase 1/2, tunnel interfaces, routing, security policies, BGP to AWS, remote-access (GlobalProtect) reachability to branches.
**Out of scope:** WAN circuit provisioning, AWS VPC design, LAN switching.

---

## 2. Review / discovery

### Collect
| Item | From |
|---|---|
| Palo Alto running-config (XML) | Device → Setup → Operations → Export named configuration |
| FortiGate full config | `Backup → Configuration` (unencrypted for review only, and delete it afterwards) |
| AWS VPN connection config | VPC → Site-to-Site VPN → Download configuration (Fortinet / Palo Alto format) |
| Public IP of every site | ISP handoff documents. **Confirm it is static.** |
| LAN subnets of every site, VPN pool, VPC CIDR | Configs + AWS console |

### Extract facts from the existing configs
```bash
# Does the HQ firewall already know about the new peer?
grep -n -i "<SITE_B_NAME>\|<SITE_B_WAN_IP>" running-config.xml

# Palo Alto: IKE gateways, tunnels, proxy-IDs
grep -n -i "ike-gateway\|ipsec-tunnel\|proxy-id\|peer-address\|tunnel\.[0-9]" running-config.xml

# FortiGate: phase1/phase2, selectors, remote gateways
grep -n -i "phase1-interface\|phase2-interface\|remote-gw\|src-subnet\|dst-subnet\|src-name\|dst-name" fgt.conf
```

### Questions to answer before planning
1. Will the new site's WAN IP be **static**? A dynamic WAN IP rules out a standard AWS customer gateway and complicates the PAN peer.
2. Do remote-access (VPN) users need to reach the new site?
3. Does an existing site already have tunnels to the **same** AWS VPC? If so, plan the routing preference to avoid asymmetric paths.
4. Which tunnel-inside /30s and PSKs are already in use? List them all.

---

## 3. Planning

### Design decisions
| Decision | Choice | Reason |
|---|---|---|
| Tunnel mode | Route-based (VTI) on both vendors | Adding subnets later is a route change, not a tunnel rebuild |
| PAN ↔ FGT selectors | Explicit proxy-ID pairs on PAN, matching phase2 entries on FGT | Interop fails silently if the selector sets differ |
| Branch ↔ AWS routing | BGP | AWS gives two tunnels; BGP handles failover and learns prefixes |
| Branch ↔ branch routing | Static | Small mesh; easier to reason about |
| Crypto | IKEv2, AES-256/SHA-256, DH 14+ (match what both peers support) | Avoid DH 2 / SHA-1 on new builds unless a peer forces it |

### Per-tunnel worksheet (fill one per tunnel)
| Field | Side A | Side B |
|---|---|---|
| Public IP | | |
| Tunnel interface / IP | tunnel.X / 169.254.x.1/30 | vpn-if / 169.254.x.2/30 |
| Local subnets (selectors) | | |
| Remote subnets (selectors) | | |
| IKE version / P1 proposal / DH / lifetime | | |
| P2 proposal / PFS / lifetime | | |
| PSK | stored in password vault only | |

### Risk register
| Risk | Mitigation |
|---|---|
| Selector mismatch → tunnel up, traffic dropped | Fill the worksheet; compare both configs line by line before go-live |
| Reused /30 or PSK copied from another tunnel | Allocate new values from a register; never clone a tunnel object |
| Two sites advertising into the same VPC | Decide primary/backup; use AS-path prepend or MED |
| Change locks out remote management | Keep an out-of-band path; schedule a maintenance window |

---

## 4. Deployment / configuration

### Phase 0 — Capture state before the change
1. Fill one row per tunnel in [`worksheets/tunnel-worksheet.csv`](worksheets/tunnel-worksheet.csv) (PSKs stay in the password vault).
2. Run the read-only commands in [`scripts/fortigate-vpn-state.txt`](scripts/fortigate-vpn-state.txt) on each FortiGate and [`scripts/paloalto-vpn-state.txt`](scripts/paloalto-vpn-state.txt) on the Palo Alto, and save the output as the **pre-change** baseline.
3. Record the current AWS tunnel state:
   ```bash
   AWS_PROFILE=prod AWS_REGION=us-east-1 ./scripts/aws-vpn-status.sh vpn-0123456789abcdef0
   ```
   or in PowerShell with [`Get-AwsVpnStatus.ps1`](scripts/Get-AwsVpnStatus.ps1) (AWS Tools for PowerShell).
4. Take config backups of every firewall you'll touch.

The GUI version of every phase below is in [`docs/step-by-step-gui.md`](docs/step-by-step-gui.md).

### Phase 1 — FortiGate ↔ Palo Alto
1. **FortiGate:** create address objects/groups for local and remote subnets. Remote must include the HQ LANs **and the GlobalProtect pool**.
2. **FortiGate:** create `phase1-interface` + `phase2-interface` (one phase2 per subnet pair, or use address groups). See [`fortigate-to-paloalto.conf`](configs/fortigate-to-paloalto.conf).
3. **FortiGate:** static routes for the HQ subnets via the tunnel interface. Add blackhole routes (distance 254) so traffic doesn't leak to the WAN when the tunnel is down.
4. **FortiGate:** policies LAN → tunnel and tunnel → LAN, NAT disabled.
5. **Palo Alto:** IKE crypto profile, IPsec crypto profile, IKE gateway, tunnel interface (in a VPN zone), IPsec tunnel with **proxy-IDs mirroring the FortiGate phase2 pairs exactly**. See [`paloalto-to-fortigate.set`](configs/paloalto-to-fortigate.set).
6. **Palo Alto:** static route for the branch LAN via the tunnel interface.
7. **Palo Alto:** security policies Trust ↔ VPN **and** GlobalProtect zone → VPN.
8. **Palo Alto:** add the branch LAN to the GlobalProtect split-tunnel access routes (if it isn't covered by a supernet).
9. Commit on PAN; the FortiGate applies changes immediately.

✅ **Checkpoint:** `diagnose vpn tunnel list name <tunnel>` shows SAs up; PAN `show vpn ipsec-sa tunnel <name>` shows the SA.

### Phase 2 — FortiGate ↔ AWS
1. Import the values from the AWS-generated config: two peers, inside /30s, PSKs and AWS ASN `64512` (default).
2. Two `phase1-interface` entries (one per AWS endpoint), `auto-negotiate enable` on phase2 so the FortiGate brings the tunnels up itself.
3. Assign the tunnel interface IPs from the AWS inside /30s.
4. BGP: two neighbors (the AWS side of each /30), and advertise the branch LAN with `config network`.
5. Policies LAN ↔ each tunnel, NAT disabled.
6. AWS: enable route propagation on the VPC route tables (VGW) or check the TGW route table association/propagation.

✅ **Checkpoint:** `get router info bgp summary` shows both neighbors established; the AWS console shows both tunnels **UP**.

### Phase 3 — Branch ↔ branch
Repeat Phase 1 between the FortiGates. FortiGate-to-FortiGate is simpler: it can use `0.0.0.0/0` selectors with route-based routing.

---

## 5. Validation & testing

| # | From | To | Expected | How |
|---|---|---|---|---|
| 1 | SITE-B LAN host | SITE-A server | ✅ | `ping`, `Test-NetConnection -Port 445` |
| 2 | SITE-A LAN | SITE-B LAN | ✅ | ping both ways (tests policy symmetry) |
| 3 | GlobalProtect client | SITE-B LAN | ✅ | ping from a connected laptop |
| 4 | SITE-B LAN | AWS instance | ✅ | ping/SSH to a private IP |
| 5 | AWS | SITE-B LAN | ✅ | from the instance |
| 6 | Bring AWS tunnel 1 down | AWS still reachable | ✅ via tunnel 2 | disable phase1, watch BGP |
| 7 | SITE-B → internet | Not via tunnel | ✅ | `traceroute 1.1.1.1` |

After the tests, run the state commands again and save them as the **post-change** capture. If anything fails, use the decision tree in [`docs/troubleshooting.md`](docs/troubleshooting.md).

FortiGate packet-level debugging:
```
diagnose debug reset
diagnose debug flow filter addr <dst-ip>
diagnose debug flow show function-name enable
diagnose debug flow trace start 20
diagnose debug enable
```

Palo Alto:
```
show vpn ike-sa gateway <gw>
show vpn ipsec-sa tunnel <tunnel>
test vpn ike-sa gateway <gw>
test vpn ipsec-sa tunnel <tunnel>
show counter global filter delta yes packet-filter yes
```

---

## 6. Rollback
- **PAN:** `Config → Revert to running` before commit, or load the last saved config and commit.
- **FortiGate:** disable the new phase1 interfaces (`set status down` on the tunnel interface) and delete the new policies. Keep a config backup taken immediately before the change.
- **Point of no return:** none. All changes are additive until the legacy device is removed.

---

## 7. Findings & exceptions

| # | Symptom | Root cause | Fix |
|---|---|---|---|
| F1 | Config review: branch config looked complete, but the tunnel could never form | The HQ Palo Alto had **no** IKE gateway, tunnel, route or policy for the new peer; only the branch side had been built | `grep` the HQ config for the branch WAN IP during review; build both sides |
| F2 | Config review: site-to-site would work, but **VPN users would not reach the branch** | The branch phase2 remote selector contained only the HQ LAN `/24`, not the GlobalProtect pool. Traffic sourced from the pool would hit "no matching SA" | Add the GP pool (and other HQ ranges) to the remote address group / proxy-IDs on both sides |
| F3 | Config review: VPN users would still be blocked even with the selectors fixed | No security policy from the GlobalProtect zone to the VPN zone on the PAN | Add the policy |
| F4 | AWS learns the same prefixes from two on-prem BGP speakers | HQ and the branch each have their own AWS tunnels into the same VPC | Decide primary/backup; AS-path prepend on the backup; confirm the VPC route tables |
| F5 | Config review found a new tunnel reusing the inside /30 and PSK of an existing tunnel | The tunnel object was cloned | New /30 + new PSK; keep a register |
| F6 | Config review found an IPsec crypto profile mismatch between peers | Different defaults on each device | Compare profiles side by side before go-live |

**Exceptions**
- The AWS tunnels used AES-128/SHA-1/DH 2 because the existing AWS VPN connection was created with those defaults. They were left as-is to avoid re-provisioning; upgrading them is a recommended follow-up.

---

## 8. Lessons learned
1. **Review both ends, always.** A tunnel is two configs. Search the far end for the peer IP before saying "ready".
2. **List every source that must cross the tunnel**: LANs, VPN pools and cloud CIDRs. The VPN pool is the one people forget.
3. **Never clone a tunnel object.** Clone the template, then generate new /30s and new keys.
4. **Write the selector worksheet first**, then configure from it. The worksheet becomes the record of what was built.
5. **Check for overlapping cloud paths** whenever a second site gets its own AWS tunnels.

---

## Symptoms and error messages this guide helps with

If you searched for one of these, you're in the right place:

- **AWS site-to-site VPN tunnel down with Palo Alto or FortiGate**: IKE parameters, inside tunnel addresses and BGP.
- **Palo Alto proxy ID mismatch with AWS**: Proxy IDs for route-based vs policy-based peers.
- **Both AWS VPN tunnels up but traffic uses only one**: BGP and routing preference.
- **FortiGate IPsec to AWS Virtual Private Gateway configuration**: Step-by-step setup.

## References
**Palo Alto Networks**
- [Proxy ID for IPSec VPN](https://docs.paloaltonetworks.com/network-security/ipsec-vpn/administration/get-started-with-ipsec-vpn-site-to-site/site-to-site-vpn-overview/proxy-id-for-ipsec-vpn)
- [Set up an IKE gateway](https://docs.paloaltonetworks.com/network-security/ipsec-vpn/administration/set-up-site-to-site-vpn/set-up-an-ike-gateway)
- [Set up an IPSec tunnel](https://docs.paloaltonetworks.com/network-security/ipsec-vpn/administration/set-up-site-to-site-vpn/set-up-ipsec/set-up-an-ipsec-tunnel)
- [Troubleshoot your IPSec VPN tunnel connection](https://docs.paloaltonetworks.com/content/techdocs/en_US/network-security/ipsec-vpn/administration/troubleshooting/test-vpn-connectivity.html)

**Fortinet**
- [IKEv2 IPsec site-to-site VPN to an AWS VPN gateway](https://docs.fortinet.com/document/fortigate/7.6.6/administration-guide/31670)
- [Connecting a local FortiGate to an AWS VPC VPN](https://docs.fortinet.com/document/fortigate-public-cloud/7.6.0/aws-administration-guide/506140/connecting-a-local-fortigate-to-an-aws-vpc-vpn)

**AWS**
- [Customer gateway device requirements](https://docs.aws.amazon.com/vpn/latest/s2svpn/CGRequirements.html)
- [Customer gateway options](https://docs.aws.amazon.com/vpn/latest/s2svpn/cgw-options.html)
- [Static and dynamic routing in Site-to-Site VPN](https://docs.aws.amazon.com/vpn/latest/s2svpn/vpn-static-dynamic.html)
- [AWS re:Post: Site-to-Site VPN configuration guide for FortiGate](https://repost.aws/articles/ARuES8HfYFQMOyrW1ygrYLiw/aws-site-to-site-vpn-configuration-guide-for-fortigate-firewalls)
