#!/usr/bin/env bash
# Show AWS Site-to-Site VPN tunnel status and BGP-learned route counts.
# Usage: AWS_PROFILE=<profile> AWS_REGION=us-east-1 ./aws-vpn-status.sh [vpn-connection-id]
set -eo pipefail
FILTER=""
if [ -n "$1" ]; then FILTER="--vpn-connection-ids $1"; fi
aws ec2 describe-vpn-connections $FILTER \
  --query 'VpnConnections[].{Id:VpnConnectionId,State:State,Cgw:CustomerGatewayId,Tunnels:VgwTelemetry[].{Outside:OutsideIpAddress,Status:Status,Routes:AcceptedRouteCount,Message:StatusMessage,Changed:LastStatusChange}}' \
  --output json
