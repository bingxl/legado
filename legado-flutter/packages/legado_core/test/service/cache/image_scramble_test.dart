import 'package:legado_core/src/service/cache/image_scramble.dart';
import 'package:test/test.dart';

/// 分带倒序图的带数推导。
///
/// 站点算法是 `md5(atob(文件名主体))` 取摘要末两位十六进制 `% 10 + 5`，
/// 不是「文件路径里的页码」——按页码/序号推导会得到落不到实处的值。
/// 这里的期望值是独立算好的常量，别改成测试里现算（那就成自证了）。
void main() {
  group('ImageScramble.bandCount', () {
    test('按 URL 里的 base64 文件名算带数', () {
      // token = base64url('a/b/00003.webp')，md5 末两位 0x23 → 10 条带
      expect(
        ImageScramble.bandCount(
          'https://v1.example.xyz/m/Kpwm_GkMSE/wm:0/sr:1/YS9iLzAwMDAzLndlYnA.webp',
        ),
        10,
      );
      // token = base64url('chapter/001/00012.jpg')，md5 末两位 0xff → 10 条带
      expect(
        ImageScramble.bandCount(
          'https://v1.example.xyz/m/Kpwm_GkMSE/wm:0/sr:1/Y2hhcHRlci8wMDEvMDAwMTIuanBn.jpg',
        ),
        10,
      );
      // token = base64url('x/y/z/00001.png')，md5 末两位 0xf7 → 12 条带
      expect(
        ImageScramble.bandCount(
          'https://v1.example.xyz/m/Kpwm_GkMSE/wm:0/sr:1/eC95L3ovMDAwMDEucG5n.png',
        ),
        12,
      );
    });

    test('未倒序的图返回 null', () {
      // 同一条路径但标记是 sr:0：站点原样下发，不需要还原
      expect(
        ImageScramble.bandCount(
          'https://v1.example.xyz/m/Kpwm_GkMSE/wm:0/sr:0/YS9iLzAwMDAzLndlYnA.webp',
        ),
        isNull,
      );
      // 完全没有标记段
      expect(ImageScramble.bandCount('https://a.example/x/1.jpg'), isNull);
      expect(ImageScramble.isScrambled('https://a.example/x/1.jpg'), isFalse);
    });

    test('查询串里的标记不算数', () {
      expect(
        ImageScramble.bandCount('https://a.example/x/1.jpg?p=sr:1'),
        isNull,
      );
    });

    test('非法 token 不猜带数', () {
      expect(
        ImageScramble.bandCount('https://a.example/m/sr:1/!!!notbase64!!!.webp'),
        isNull,
      );
      expect(ImageScramble.bandCount('not a url'), isNull);
    });
  });
}
