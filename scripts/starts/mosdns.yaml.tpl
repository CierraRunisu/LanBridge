log:
  level: warn
  file: "@CRASHDIR@/logs/mosdns.log"

api:
  http: "127.0.0.1:@API_PORT@"

plugins:
  # ---------- 缓存：普通缓存 + 乐观缓存（lazy cache） ----------
  - tag: cache_all
    type: cache
    args:
      size: @CACHE_SIZE@
      lazy_cache_ttl: @LAZY_TTL@
      dump_file: "@CRASHDIR@/configs/mosdns/cache.dump"
      dump_interval: 600

  # ---------- 规则数据（由 mosdns update 自动更新） ----------
  - tag: domain_direct
    type: domain_set
    args:
      files:
        - "@CRASHDIR@/mosdns/geosite_cn.txt"

  - tag: domain_proxy
    type: domain_set
    args:
      files:
        - "@CRASHDIR@/mosdns/geosite_proxy.txt"

  - tag: ip_cn
    type: ip_set
    args:
      files:
        - "@CRASHDIR@/mosdns/geoip_cn.txt"

  - tag: ip_private
    type: ip_set
    args:
      ips:
        - "0.0.0.0/8"
        - "10.0.0.0/8"
        - "100.64.0.0/10"
        - "127.0.0.0/8"
        - "169.254.0.0/16"
        - "172.16.0.0/12"
        - "192.168.0.0/16"
        - "224.0.0.0/4"
        - "240.0.0.0/4"
        - "::1/128"
        - "fc00::/7"
        - "fe80::/10"

  # ---------- 国内加密 DNS（DoH 直连；so_mark 让本机流量绕过 TPROXY 直连） ----------
  - tag: forward_domestic
    type: forward
    args:
      concurrent: @CONCURRENT@
      # forward 从随机起点选择相邻上游；交错排列保证两路来自不同服务商。
      upstreams:
        - tag: ali_doh_1
          addr: "https://dns.alidns.com/dns-query"
          dial_addr: "223.5.5.5"
          so_mark: @OUT_MARK_DEC@
        - tag: tencent_doh_1
          addr: "https://doh.pub/dns-query"
          dial_addr: "1.12.12.12"
          so_mark: @OUT_MARK_DEC@
        - tag: ali_doh_2
          addr: "https://dns.alidns.com/dns-query"
          dial_addr: "223.6.6.6"
          so_mark: @OUT_MARK_DEC@
        - tag: tencent_doh_2
          addr: "https://doh.pub/dns-query"
          dial_addr: "120.53.53.53"
          so_mark: @OUT_MARK_DEC@

  # ---------- 国外加密 DNS（DoH 经 Xray SOCKS 代理，避免污染/DNS 泄漏） ----------
  - tag: forward_overseas
    type: forward
    args:
      concurrent: @CONCURRENT@
      upstreams:
        - tag: google_doh_1
          addr: "https://dns.google/dns-query"
          dial_addr: "8.8.8.8"
          socks5: "127.0.0.1:@SOCKS_PORT@"
        - tag: cloudflare_doh
          addr: "https://cloudflare-dns.com/dns-query"
          dial_addr: "1.1.1.1"
          socks5: "127.0.0.1:@SOCKS_PORT@"
        - tag: google_doh_2
          addr: "https://dns.google/dns-query"
          dial_addr: "8.8.4.4"
          socks5: "127.0.0.1:@SOCKS_PORT@"
        - tag: quad9_doh
          addr: "https://dns11.quad9.net/dns-query"
          dial_addr: "9.9.9.11"
          socks5: "127.0.0.1:@SOCKS_PORT@"

  # ---------- 分流/回退序列 ----------
  - tag: fallback_primary
    type: sequence
    args:
      - exec: $forward_domestic
      - matches:
          - resp_ip $ip_cn
        exec: accept
      - matches:
          - "!resp_ip $ip_cn"
        exec: drop_resp

  - tag: fallback_secondary
    type: sequence
    args:
      - exec: $forward_overseas

  - tag: fallback_unknown
    type: fallback
    args:
      primary: fallback_primary
      secondary: fallback_secondary
      threshold: @FALLBACK_THRESHOLD@
      always_standby: true

  - tag: main
    type: sequence
    args:
      # 过滤 HTTPS/SVCB(65) 与 ANY(255) 查询
      - matches:
          - qtype 65 255
        exec: reject 5
      # 命中缓存（含乐观缓存）直接返回；缓存最终应答
      - exec: $cache_all
      - matches:
          - has_resp
        exec: accept
      # 明确的国外域名 → 国外加密 DNS
      - matches:
          - qname $domain_proxy
        exec: $forward_overseas
      - matches:
          - has_resp
        exec: accept
      # 明确的国内域名 → 国内加密 DNS
      - matches:
          - qname $domain_direct
        exec: $forward_domestic
      - matches:
          - has_resp
        exec: accept
      # 列表外域名：先国内解析，IP 不是大陆 IP 则改用国外 DNS（防污染）
      - exec: $fallback_unknown
      - exec: accept

  # ---------- 监听 9995（UDP + TCP） ----------
  - tag: server_udp
    type: udp_server
    args:
      entry: main
      listen: "0.0.0.0:@MOSDNS_PORT@"

  - tag: server_tcp
    type: tcp_server
    args:
      entry: main
      listen: "0.0.0.0:@MOSDNS_PORT@"
