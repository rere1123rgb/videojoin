"""앱에 넣는 최상위 인증서 목록(lib/engine/ca_bundle.dart)을 certifi 로 새로 만든다.

    pip install -U certifi
    python tool/update_ca_bundle.py
"""
from pathlib import Path

import certifi

pem = Path(certifi.where()).read_text(encoding='utf-8')
assert "'''" not in pem
out = Path(__file__).resolve().parent.parent / 'lib' / 'engine' / 'ca_bundle.dart'
out.write_text(
    '// 자동 생성: python tool/update_ca_bundle.py (certifi '
    + certifi.__version__
    + ', Mozilla 최상위 인증서). 손으로 고치지 않는다.\n'
    + '//\n'
    + '// Windows 는 최상위 인증서를 필요할 때 받아 오는데, 이 앱의 접속(Dart)은 그 받아\n'
    + '// 오기를 일으키지 못한다. 새로 설치했거나 오래 안 쓴 PC 에서 업데이트 확인이\n'
    + '// 인증서 오류로 막히지 않게 이 목록을 Windows 목록과 함께 쓴다.\n\n'
    + "const String kCaBundle = r'''\n" + pem + "''';\n",
    encoding='utf-8', newline='\n')
print(out, len(pem))
