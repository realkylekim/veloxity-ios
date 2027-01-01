# A server that speaks ES2+ (SGP.22) for the test of the client. It gives out no eSIMs.
import http.server, json, os, ssl, sys
here = sys.argv[1]; orders = {}; count = [0]
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length']))); what = self.path.rsplit('/', 1)[1]; out = {}; why = None
        if not self.path.startswith('/gsma/rsp2/es2plus/') or not self.headers['X-Admin-Protocol'].startswith('gsma/rsp/v2') or not body['header']['functionRequesterIdentifier'] or not body['header']['functionCallIdentifier'] or not self.connection.getpeercert(): why = 'malformed'
        elif what == 'downloadOrder': count[0] += 1; out['iccid'] = '8900000000000000%03d' % count[0]; orders[out['iccid']] = body.get('eid')
        elif body.get('iccid') not in orders: why = 'unknown ICCID'
        elif what == 'confirmOrder': why = None if body['releaseFlag'] is True else 'flag'; out['matchingId'] = 'M-%d' % count[0]; out['smdpAddress'] = 'smdp.example.com'
        elif what == 'cancelOrder': orders.pop(body['iccid'])
        status = {'status': 'Failed', 'statusCodeData': {'subjectCode': '8.2.1', 'reasonCode': '3.9', 'message': why}} if why else {'status': 'Executed-Success'}
        out['header'] = {'functionExecutionStatus': status}; data = json.dumps(out).encode(); self.send_response(200); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H); c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(here + '/s.pem', here + '/s.key'); c.load_verify_locations(here + '/c.pem'); c.verify_mode = ssl.CERT_REQUIRED
s.socket = c.wrap_socket(s.socket, server_side=True)
parent = os.getppid()
print(s.server_address[1], flush=True)
# Also release the listener if XCTest exits before its normal teardown.
s.timeout = 0.5
with s:
    while os.getppid() == parent:
        s.handle_request()
