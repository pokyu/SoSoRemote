import re, sys
from urllib.parse import urlsplit
value = sys.argv[1]
try:
    url = urlsplit(value)
    valid = (re.fullmatch(r'https://[a-zA-Z0-9.-]+(?::[0-9]+)?(?:/[a-zA-Z0-9._/-]*)?', value)
             and url.hostname and url.hostname not in ('localhost', 'localhost.')
             and not url.hostname.startswith('127.') and url.port != 0
             and all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', part)
                     for part in url.hostname.split('.')))
except ValueError:
    valid = False
if not valid:
    sys.exit('请填写有效的 HTTPS 服务地址，不要包含密码、参数、片段或本机回环地址。')
