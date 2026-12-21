"""Render two anonymous, synthetic pages for the offline retrieval quality check."""
from pathlib import Path
import sys

from PIL import Image, ImageDraw, ImageFont


def render(path, width, height, lines, monospace=False):
    paper = Image.new('RGB', (width, height), 'white')
    draw = ImageDraw.Draw(paper)
    font_name = 'consola.ttf' if monospace else 'times.ttf'
    font = ImageFont.truetype(font_name, 22)
    for index, line in enumerate(lines):
        draw.text((24, 24 + index * 32), line, fill='black', font=font)
    paper.save(path)


def main(folder):
    render(folder / '11.png', 336, 530, [
        '    NORTH MARKET', '    SALES RECEIPT', '----------------------',
        'Date        2025-03-19', 'Till 02      Sale 0064',
        'Apples            3.00', 'Bread             4.00',
        'Milk              2.00', '----------------------',
        'TOTAL             9.00', 'Cash             10.00',
        'Change            1.00', '', 'Thank you!',
    ], monospace=True)
    render(folder / '12.png', 580, 390, [
        'The garden in spring', '',
        'Sunlight reaches the beds early in the morning.',
        'The soil holds water after the rain. In the shade,',
        'ferns grow between the stones along the path.',
        'A small tree stands behind the flowers.',
        'Bees move among the open blossoms and return',
        'to the same corner before the evening comes.',
    ])


if __name__ == '__main__':
    main(Path(sys.argv[1]))
