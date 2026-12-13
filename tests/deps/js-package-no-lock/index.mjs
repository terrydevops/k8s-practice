// Negative fixture (scripts/deps.sh): the import is fine; package.json has no lockfile.
import http from 'node:http'
http.createServer().listen(8080)
