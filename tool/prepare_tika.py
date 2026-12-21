"""Install the pinned Tika jar and compile the local DOCX worker using a JDK."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
from urllib.request import urlopen

from tika_docx import JAR, RUNTIME

URL = 'https://repo.maven.apache.org/maven2/org/apache/tika/tika-app/3.4.0/' + JAR
# https://downloads.apache.org/tika/3.4.0/tika-app-3.4.0.jar.sha512
SHA512 = '023e7cd72f8e07a44e8dd49a168b5ae44ad9eaf1d4178319803c35057becad7b21f3cbcb35df5f7f5df1e111322c7a3bab077d122e5790d0c4ff7d6a30857e81'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--java-home', required=True, type=Path)
    source = parser.add_mutually_exclusive_group()
    source.add_argument('--jar', type=Path, help='offline copy of the official Tika jar')
    source.add_argument('--download', action='store_true')
    args = parser.parse_args()
    home = args.java_home.resolve(strict=True)
    RUNTIME.mkdir(parents=True, exist_ok=True)
    installed = RUNTIME / JAR
    with TemporaryDirectory(dir=RUNTIME) as folder:
        temp = Path(folder)
        staged = temp / JAR
        if args.jar:
            shutil.copyfile(args.jar, staged)
        elif args.download:
            with urlopen(URL, timeout=60) as response, staged.open('wb') as output:
                shutil.copyfileobj(response, output)
        library = staged if staged.exists() else installed
        with library.open('rb') as stream:
            if hashlib.file_digest(stream, 'sha512').hexdigest() != SHA512:
                raise ValueError('Tika SHA-512 mismatch')
        classes = temp / 'classes'
        classes.mkdir()
        subprocess.run([home / 'bin/javac', '--release', '17', '-proc:none', '-cp', library,
                        '-d', classes, Path(__file__).with_name('TikaDocxReader.java')], check=True)
        adapter = temp / 'docx-worker.jar'
        subprocess.run([home / 'bin/jar', '--create', '--file', adapter, '-C', classes, '.'], check=True)
        config = temp / 'java-home.txt'
        config.write_text(str(home), encoding='utf-8')
        if staged.exists():
            staged.replace(installed)
        adapter.replace(RUNTIME / adapter.name)
        config.replace(RUNTIME / config.name)
    print(f'Installed {JAR}; SHA-512 verified; Java at {home}')


if __name__ == '__main__':
    main()
