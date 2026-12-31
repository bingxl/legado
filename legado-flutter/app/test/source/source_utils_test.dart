import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/source/source_utils.dart';

void main() {
  group('domainOf', () {
    test('取主机名', () {
      expect(
        SourceUtils.domainOf('https://www.example.com/a/b?c=1'),
        'www.example.com',
      );
      expect(SourceUtils.domainOf('  https://a.b.c  '), 'a.b.c');
    });

    test('非法 URL 退化为原串', () {
      expect(SourceUtils.domainOf('not a url'), 'not a url');
      expect(SourceUtils.domainOf(''), '');
    });
  });

  group('splitGroups', () {
    test('支持中英文逗号与分号', () {
      expect(SourceUtils.splitGroups('A,B；C，D;E'), ['A', 'B', 'C', 'D', 'E']);
    });

    test('空值返回空列表', () {
      expect(SourceUtils.splitGroups(null), isEmpty);
      expect(SourceUtils.splitGroups('  '), isEmpty);
      expect(SourceUtils.splitGroups(',,'), isEmpty);
    });
  });

  group('过滤', () {
    final src = <String, dynamic>{
      'name': '起点中文',
      'url': 'https://www.qidian.com',
      'group': '小说, 男频',
    };

    test('matchesQuery 命中名称/地址/分组', () {
      expect(SourceUtils.matchesQuery(src, '起点'), isTrue);
      expect(SourceUtils.matchesQuery(src, 'QIDIAN'), isTrue);
      expect(SourceUtils.matchesQuery(src, '男频'), isTrue);
      expect(SourceUtils.matchesQuery(src, '不可能'), isFalse);
      expect(SourceUtils.matchesQuery(src, '  '), isTrue);
    });

    test('inGroup 按逗号切分后精确匹配', () {
      expect(SourceUtils.inGroup(src, ''), isTrue);
      expect(SourceUtils.inGroup(src, '小说'), isTrue);
      expect(SourceUtils.inGroup(src, '男'), isFalse);
    });
  });

  group('checkRawJson', () {
    test('空内容视为未填写，不算错', () {
      expect(SourceUtils.checkRawJson('   '), isNull);
    });

    test('合法对象通过', () {
      expect(
        SourceUtils.checkRawJson('{"bookSourceUrl":"https://a.com"}'),
        isNull,
      );
    });

    test('数组不是单个书源', () {
      expect(SourceUtils.checkRawJson('[]'), contains('JSON 对象'));
    });

    test('语法错误给出提示', () {
      final err = SourceUtils.checkRawJson('{"a": }');
      expect(err, isNotNull);
      expect(err, contains('JSON 格式错误'));
    });
  });

  group('prettyJson', () {
    test('压缩 JSON 会被格式化', () {
      expect(
        SourceUtils.prettyJson('{"a":1,"b":[2]}'),
        '{\n  "a": 1,\n  "b": [\n    2\n  ]\n}',
      );
    });

    test('非法 JSON 原样返回', () {
      expect(SourceUtils.prettyJson('{oops'), '{oops');
    });
  });

  group('extractRawFields', () {
    test('提取关键字段', () {
      final fields = SourceUtils.extractRawFields(
        '{"bookSourceName":"A","bookSourceUrl":"https://a.com",'
        '"bookSourceGroup":"g","bookSourceComment":"c"}',
      );
      expect(fields['name'], 'A');
      expect(fields['url'], 'https://a.com');
      expect(fields['group'], 'g');
      expect(fields['comment'], 'c');
    });

    test('缺失或非法时返回空', () {
      expect(SourceUtils.extractRawFields('{"other":1}'), isEmpty);
      expect(SourceUtils.extractRawFields('not json'), isEmpty);
    });
  });

  group('复制/粘贴书源', () {
    test('解析单个书源对象', () {
      final source = SourceUtils.parseSourceText(
        '{"bookSourceName":"A","bookSourceUrl":"https://a.com"}',
      );
      expect(source?['bookSourceName'], 'A');
      expect(source?['bookSourceUrl'], 'https://a.com');
    });

    test('数组取第一个可识别书源', () {
      final source = SourceUtils.parseSourceText(
        '[{"other":1},{"bookSourceName":"B","bookSourceUrl":"https://b.com"}]',
      );
      expect(source?['bookSourceName'], 'B');
    });

    test('空内容/非法 JSON/无书源字段返回 null', () {
      expect(SourceUtils.parseSourceText('  '), isNull);
      expect(SourceUtils.parseSourceText('{oops'), isNull);
      expect(SourceUtils.parseSourceText('[]'), isNull);
      expect(SourceUtils.parseSourceText('{"other":1}'), isNull);
      // 旧版 `searchUrl` 需要迁移转换，编辑页不静默当成现代书源。
      expect(SourceUtils.parseSourceText('{"searchUrl":"/search"}'), isNull);
    });

    test('合成时表单覆盖管理字段并保留规则', () {
      final text = SourceUtils.composeSourceJson(
        raw:
            '{"bookSourceUrl":"https://old.com","bookSourceName":"旧名",'
            '"ruleSearch":{"bookList":"//li"},'
            '"enabled":false,"customOrder":1}',
        name: '新名',
        group: '分组',
        url: 'https://new.com',
        comment: '备注',
        enabled: true,
        order: 9,
      );
      final map = SourceUtils.parseSourceText(text)!;
      expect(map['bookSourceUrl'], 'https://new.com');
      expect(map['bookSourceName'], '新名');
      expect(map['bookSourceGroup'], '分组');
      expect(map['bookSourceComment'], '备注');
      expect(map['enabled'], isTrue);
      expect(map['customOrder'], 9);
      expect((map['ruleSearch'] as Map)['bookList'], '//li');
    });

    test('raw 为空时也能生成草稿对象', () {
      final text = SourceUtils.composeSourceJson(
        raw: '',
        name: '',
        group: '',
        url: 'https://a.com',
        comment: '',
        enabled: false,
        order: 0,
      );
      final map = SourceUtils.parseSourceText(text)!;
      expect(map['bookSourceUrl'], 'https://a.com');
      expect(map['enabled'], isFalse);
    });
  });

  group('多选集合操作', () {
    test('全选并入可见项，保留不可见的已选项', () {
      // 已选 1 来自别的分组/搜索结果，全选当前可见（2、3）不能把它丢掉。
      expect(SourceUtils.withAllSelected({1}, [2, 3]), {1, 2, 3});
      expect(SourceUtils.withAllSelected(<int>{}, [2, 3]), {2, 3});
    });

    test('全选幂等', () {
      expect(SourceUtils.withAllSelected({1, 2}, [1, 2]), {1, 2});
    });

    test('反选只翻转可见项，不可见项保持原状', () {
      expect(SourceUtils.withInvertedSelection({1, 2}, [2, 3]), {1, 3});
      expect(SourceUtils.withInvertedSelection(<int>{}, [1, 2]), {1, 2});
    });

    test('已全选可见项时反选等于清空可见项', () {
      expect(SourceUtils.withInvertedSelection({1, 2, 3}, [1, 2]), {3});
      expect(SourceUtils.withInvertedSelection({1, 2}, [1, 2]), isEmpty);
    });

    test('可见为空时三个操作都不改变已选', () {
      expect(SourceUtils.withAllSelected({5}, const []), {5});
      expect(SourceUtils.withInvertedSelection({5}, const []), {5});
    });
  });

  group('导入结果', () {
    test('汇总计数', () {
      final msg = SourceUtils.importSummary({
        'imported': 2,
        'updated': 1,
        'skipped': 3,
        'failures': [
          {'name': 'x', 'reason': 'y'},
        ],
      });
      expect(msg, '新增 2 / 更新 1 / 跳过 3 / 失败 1');
    });

    test('无失败时不追加失败项', () {
      expect(SourceUtils.importSummary({'imported': 1}), '新增 1 / 更新 0 / 跳过 0');
    });

    test('视频源旧结果键 added 同样可汇总', () {
      expect(
        SourceUtils.importSummary({
          'added': 2,
          'updated': 1,
          'skipped': 0,
          'failures': [
            {'name': 'x', 'reason': 'y'},
          ],
        }),
        '新增 2 / 更新 1 / 跳过 0 / 失败 1',
      );
    });

    test('第一条失败原因', () {
      expect(
        SourceUtils.firstImportFailure({
          'failures': [
            {'name': '坏源', 'reason': '解析失败'},
          ],
        }),
        '坏源：解析失败',
      );
      expect(SourceUtils.firstImportFailure({}), isNull);
    });
  });

  group('调试阶段归类', () {
    test('字段映射到阶段', () {
      expect(SourceUtils.stageOfField('search'), '搜索');
      expect(SourceUtils.stageOfField('explore'), '发现');
      expect(SourceUtils.stageOfField('info'), '详情');
      expect(SourceUtils.stageOfField('toc'), '目录');
      expect(SourceUtils.stageOfField('content'), '正文');
      expect(SourceUtils.stageOfField('ruleSearch.name'), '规则完整性');
      expect(SourceUtils.stageOfField('bookSourceUrl'), '基本信息');
      expect(SourceUtils.stageOfField(''), '其他');
      expect(SourceUtils.stageOfField('whatever'), '其他');
    });

    test('阶段排序稳定', () {
      expect(
        SourceUtils.stageRank('基本信息'),
        lessThan(SourceUtils.stageRank('搜索')),
      );
      expect(
        SourceUtils.stageRank('正文'),
        lessThan(SourceUtils.stageRank('其他')),
      );
      expect(SourceUtils.stageRank('未知'), SourceUtils.stageOrder.length);
    });

    test('未命中判定', () {
      expect(SourceUtils.isMiss('error', '随便'), isTrue);
      expect(SourceUtils.isMiss('info', '搜索失败: timeout'), isTrue);
      expect(SourceUtils.isMiss('info', '搜索无结果'), isTrue);
      expect(SourceUtils.isMiss('info', 'text 为空'), isTrue);
      expect(SourceUtils.isMiss('warning', '可能无法解析列表'), isTrue);
      expect(SourceUtils.isMiss('info', '搜索成功，命中 3 条'), isFalse);
    });

    test('命中数提取', () {
      expect(SourceUtils.hitCountOf('搜索成功，命中 12 条'), 12);
      expect(SourceUtils.hitCountOf('目录解析成功，共 340 章'), 340);
      expect(SourceUtils.hitCountOf('正文解析成功(1024 字)'), 1024);
      expect(SourceUtils.hitCountOf('没有任何数字'), isNull);
    });
  });

  group('时间格式化', () {
    test('timeOfDay 输出本地时分秒', () {
      final iso = DateTime(2026, 11, 18, 9, 5, 3).toIso8601String();
      expect(SourceUtils.timeOfDay(iso), '09:05:03');
    });

    test('非法输入返回空/占位', () {
      expect(SourceUtils.timeOfDay(null), '');
      expect(SourceUtils.timeOfDay('x'), '');
      expect(SourceUtils.dateOf(null), '—');
      expect(SourceUtils.dateOf('x'), '—');
    });

    test('dateOf 输出日期', () {
      final iso = DateTime(2026, 1, 2, 3, 4, 5).toIso8601String();
      expect(SourceUtils.dateOf(iso), '2026-01-02');
    });
  });
}
