// Constant load through the proxy, for the two mandatory proofs of Session 11.
//
//   bash scripts/loadtest.sh staging 120s 20
//
// What to read in the summary:
//   http_req_failed ........ must be 0.00%  (0 out of N)        <- PROOF 1
//   served_by_blue / _green  both > 0: the switch happened DURING the test
//   latency_blue / _green .. p(95) before and after the switch
//
// The run FAILS (exit code 99) if a single request fails.

import http from 'k6/http';
import { check } from 'k6';
import { Counter, Trend } from 'k6/metrics';

const BASE_URL = __ENV.BASE_URL || 'http://proxy';

// The proxy adds "X-Colour: blue|green" to every response
// (deploy/nginx/app.conf.template), so each request knows who served it.
const servedByBlue = new Counter('served_by_blue');
const servedByGreen = new Counter('served_by_green');
const latencyBlue = new Trend('latency_blue', true);
const latencyGreen = new Trend('latency_green', true);

export const options = {
  scenarios: {
    steady: {
      // A constant ARRIVAL rate: requests keep coming at the same pace even
      // when the system slows down - like real users, unlike a closed loop.
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 20),
      timeUnit: '1s',
      duration: __ENV.DURATION || '120s',
      preAllocatedVUs: 20,
      maxVUs: 200,
    },
  },
  thresholds: {
    http_req_failed: ['rate==0'],
    checks: ['rate==1'],
  },
  summaryTrendStats: ['avg', 'med', 'p(95)', 'max'],
};

export default function () {
  const res = http.get(`${BASE_URL}/api/products?page=1&pageSize=5`);

  check(res, { 'status is 200': (r) => r.status === 200 });

  const colour = res.headers['X-Colour'];
  if (colour === 'blue') {
    servedByBlue.add(1);
    latencyBlue.add(res.timings.duration);
  } else if (colour === 'green') {
    servedByGreen.add(1);
    latencyGreen.add(res.timings.duration);
  }
}
