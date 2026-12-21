"""Generate anonymous, invented documents in a caller-owned test directory."""
from pathlib import Path
import sys
from zipfile import ZipFile

from PIL import Image, ImageDraw, ImageFont


def main(root):
    font = ImageFont.truetype('msyh.ttc', 52)
    for stem, issuer in [('001', '华为技术有限公司'), ('002', '中航技术有限公司')]:
        sheet = Image.new('RGB', (1100, 360), 'white')
        draw = ImageDraw.Draw(sheet)
        draw.text((55, 30), issuer, font=font, fill='black')
        draw.text((55, 130), '实习证明 PROJECT 7358', font=font, fill='black')
        if stem == '001':
            sheet.save(root / '001.png')
            sheet.save(root / '003.pdf', resolution=144)
        else:
            sheet.save(root / '002.bmp')
            sheet.save(root / '004.webp', lossless=True)
    (root / '005.csv').write_bytes('编号,名称\n7,"铜线,红色"'.encode('gb18030'))
    (root / '006.json').write_text('{"records":[{"item":"铝板"}]}', encoding='utf-16')
    (root / '007.html').write_text('<style>omitstyle</style><p>光学镜片</p><script>omitscript</script>', encoding='utf-8')
    (root / '008.xml').write_text('<sheet><item>玻璃纤维</item></sheet>', encoding='utf-8')
    (root / '009.py').write_text('def stock_count(): return 7721', encoding='utf-8')
    (root / '010.txt').write_text('中文编码备注', encoding='utf-16')
    with ZipFile(root / '011.pptx', 'w') as z:
        z.writestr('ppt/presentation.xml', '<p xmlns:r="urn:r"><sldIdLst><sldId r:id="b"/><sldId r:id="a"/></sldIdLst></p>')
        z.writestr('ppt/_rels/presentation.xml.rels', '<Relationships><Relationship Id="a" Type="urn:r/slide" Target="slides/slide1.xml"/><Relationship Id="b" Type="urn:r/slide" Target="slides/slide2.xml"/></Relationships>')
        for i, text in enumerate(['光纤连接器', '太阳能电池'], 1):
            z.writestr(f'ppt/slides/slide{i}.xml', f'<slide><p><r><t>{text}</t></r></p></slide>')


def word_samples(root):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'models/document-runtime'))
    from docx import Document
    for name, issuer, token in [('001', '华为', '蓝铜'), ('002', '中航', '青石')]:
        document = Document()
        document.sections[0].header.paragraphs[0].text = token + '归档'
        document.add_paragraph(issuer + '技术有限公司 实习证明')
        table = document.add_table(rows=1, cols=2)
        table.cell(0, 0).text = '项目记录'
        table.cell(0, 1).add_table(rows=1, cols=1).cell(0, 0).text = token + '样品'
        document.save(root / (name + '.docx'))


if __name__ == '__main__':
    root = Path(sys.argv[1])
    if sys.argv[2:] == ['--word']:
        word_samples(root)
    else:
        main(root)
