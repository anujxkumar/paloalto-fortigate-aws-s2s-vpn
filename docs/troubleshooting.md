# Troubleshooting by symptom

Always work on **both ends at the same time**: one engineer per firewall, same timestamp.

## 1. Tunnel never comes up (no IKE SA)

| Check | FortiGate | Palo Alto | AWS |
|---|---|---|---|
| Is IKE reaching the peer? | `diagnose sniffer packet wan1 'host <peer> and (port 500 or port 4500)' 4 20` | `show counter global filter delta yes` + packet capture on UDP 500 | Tunnel status = DOWN, check "Status message" |
| IKE negotiation log | `diagnose debug application ike -1` then `diagnose debug enable` | `less mp-log ikemgr.log` | CloudWatch tunnel logs (if enabled) |
| Is the peer configured at all? | `show vpn ipsec phase1-interface` | `show vpn ike-sa gateway <gw>` | VPN connection exists, CGW IP correct |

**Typical causes and their log hints**
| Log says | Meaning | Fix |
|---|---|---|
| `no SA proposal chosen` / `NO_PROPOSAL_CHOSEN` | Phase 1 crypto mismatch | Align encryption/hash/DH/IKE version |
| `AUTHENTICATION_FAILED` / `pre-shared key mismatch` | PSK or IKE ID mismatch | Re-paste the PSK on both sides; check local/peer IDs |
| Nothing at all in the logs | Packets don't arrive | Wrong peer IP, upstream firewall/ISP blocking UDP 500/4500, or the peer object is missing (the classic case: only one side was built) |

## 2. Phase 1 up, phase 2 down
| Log says | Meaning | Fix |
|---|---|---|
| `TS_UNACCEPTABLE` / `no matching proxy-id` / `received invalid traffic selectors` | Selectors / proxy-IDs differ | Mirror every pair exactly; one PAN proxy-ID per FortiGate selector |
| `NO_PROPOSAL_CHOSEN` (in CHILD_SA) | Phase 2 crypto or PFS group mismatch | Align ESP transforms and PFS group |

FortiGate: `diagnose vpn tunnel list name <tunnel>` shows each SA and its selectors.
Palo Alto: `show vpn ipsec-sa tunnel <tunnel>` and `show vpn flow tunnel-id <id>`.

## 3. Tunnel up, traffic doesn't pass
Work through the path hop by hop:
1. **Route on the source side?** FortiGate `get router info routing-table details <dst>`; PAN `test routing fib-lookup virtual-router default ip <dst>`.
2. **Policy allows it?** FortiGate `diagnose debug flow` (see below); PAN `test security-policy-match from <zone> to <zone> source <ip> destination <ip> protocol 6 destination-port 443`.
3. **Does the selector include this source?** Traffic from a range that isn't in the selectors (e.g. the VPN client pool) is dropped with "no matching SA". Add the range on both sides.
4. **Return route on the far side?** It needs a route back to the source subnet via the tunnel.
5. **NAT applied by mistake?** Tunnel policies must have NAT disabled.

FortiGate packet flow trace:
~~~
diagnose debug reset
diagnose debug flow filter addr <dst-ip>
diagnose debug flow show function-name enable
diagnose debug flow trace start 20
diagnose debug enable
# reproduce, then
diagnose debug disable
~~~
Look for `Denied by forward policy check` (policy), `no route` (routing) or `enter IPSec interface` (good).

## 4. AWS: tunnel up, BGP down
| Check | Command |
|---|---|
| BGP neighbor state | FortiGate `get router info bgp summary` |
| Tunnel inside IPs | `diagnose ip address list` on the tunnel interface; must match the AWS /30 exactly |
| ASN | Remote AS 64512 (or your custom Amazon ASN), local AS = the customer gateway ASN |
| Routes advertised | `get router info bgp neighbors <ip> advertised-routes` |
| Routes learned | `get router info bgp neighbors <ip> routes` |

## 5. Intermittent drops
- **SA lifetime mismatch:** one side rekeys while the other still uses the old SA. Align lifetimes.
- **DPD too aggressive** on a lossy link: relax the interval.
- **Two paths to AWS** (HQ and branch both advertise the same prefixes): asymmetric return. Set the path preference with AS-path prepend.
