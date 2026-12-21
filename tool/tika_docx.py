"""Use the project-local Apache Tika runtime over a bounded binary pipe."""
import atexit
import os
from pathlib import Path
import struct
import subprocess
from threading import Timer

RUNTIME = Path(__file__).resolve().parents[1] / 'models/tika-runtime'
JAR = 'tika-app-3.4.0.jar'
worker = None


class TikaNotInstalled(RuntimeError):
    pass


def close():
    global worker
    if worker is not None:
        try:
            worker.stdin.close()
            worker.wait(timeout=2)
        except (OSError, subprocess.TimeoutExpired):
            worker.kill()
            worker.wait()
        finally:
            worker.stdout.close()
            worker = None


atexit.register(close)


def start():
    config = RUNTIME / 'java-home.txt'
    home = (config.read_text(encoding='utf-8-sig').strip() if config.is_file()
            else os.environ.get('JAVA_HOME', ''))
    java = Path(home) / 'bin' / ('java.exe' if os.name == 'nt' else 'java')
    if not (java.is_absolute() and java.is_file() and (RUNTIME / JAR).is_file()
            and (RUNTIME / 'docx-worker.jar').is_file()):
        raise TikaNotInstalled('请按 README 配置本地 Apache Tika 运行环境')
    return subprocess.Popen(
        [str(java), '-Xmx512m', '-Djava.awt.headless=true', '-cp',
         os.pathsep.join(map(str, (RUNTIME / 'docx-worker.jar', RUNTIME / JAR))), 'TikaDocxReader'],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))


def read_word(stream):
    global worker
    data = stream.read(128 * 1024 * 1024 + 1)
    if not 0 < len(data) <= 128 * 1024 * 1024:
        raise ValueError('Word 文件大小超出读取范围')
    if worker is None or worker.poll() is not None:
        close()
        worker = start()
    timer = Timer(60, worker.kill)
    timer.daemon = True
    timer.start()
    try:
        worker.stdin.write(struct.pack('>I', len(data)))
        worker.stdin.write(data)
        worker.stdin.flush()
        header = worker.stdout.read(5)
        if len(header) != 5:
            raise OSError('Apache Tika 超时或进程提前退出')
        status, length = struct.unpack('>BI', header)
        if status not in (0, 1) or length > 32 * 1024 * 1024:
            raise OSError('Apache Tika 返回的数据超出读取限制')
        response = worker.stdout.read(length)
        if len(response) != length:
            raise OSError('Apache Tika 返回的数据不完整')
    except OSError:
        close()
        raise
    finally:
        timer.cancel()
        timer.join()
    if status:
        raise ValueError(f'Apache Tika 无法提取正文（{response.decode("ascii")}）')
    return response.decode('utf-8')
