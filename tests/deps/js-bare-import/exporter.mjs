// Negative fixture (scripts/deps.sh): bare specifiers resolve through
// node_modules or a registry, not to Node's built-ins only.
import http from 'http'
import { request } from 'undici'
export { default as fmt } from './fmt.mjs'
http.createServer(() => request('http://example.invalid')).listen(8080)
