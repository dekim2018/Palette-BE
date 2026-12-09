#!/usr/bin/env python3
"""
가짜 회원 서비스(판매자 조회 내부 API만). 정산 관리자 미리보기·목록이 상호명과 제재 여부를 읽으려고 부르는
/internal/v1/sellers 를 흉내 낸다. 회원 서비스(DB, Redis, Kafka)를 통째로 띄우지 않고 정산 API만 확인할 때 쓴다.

  GET /internal/v1/sellers?ids=1,2,3       → 200 {resultCode, msg, data: [SellerDto...]}
  GET /internal/v1/sellers/{id}            → 200 {data: SellerDto}
  GET /internal/v1/sellers/by-member/{id}  → 200 {data: SellerDto}
모든 판매자는 APPROVED(제재 없음), 상호명 "측정 판매자 {id}", 회원 ID = 판매자 ID.

사용: python3 fake_member.py [포트, 기본 8081]
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse


def seller(sid: int) -> dict:
    return {"sellerId": sid, "memberId": sid, "businessName": f"측정 판매자 {sid}", "status": "APPROVED"}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        parts = [p for p in url.path.split("/") if p]
        data = None
        if parts[:3] == ["internal", "v1", "sellers"]:
            if len(parts) == 3:
                ids = []
                for v in parse_qs(url.query).get("ids", []):
                    ids += [int(x) for x in v.split(",") if x]
                data = [seller(i) for i in ids]
            elif len(parts) == 4:
                data = seller(int(parts[3]))
            elif len(parts) == 5 and parts[3] == "by-member":
                data = seller(int(parts[4]))
        if data is None:
            self.send_response(404)
            self.end_headers()
            return
        body = json.dumps({"resultCode": "200-1", "msg": "ok", "data": data}, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8081
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
