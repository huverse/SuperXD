// Mihon brand_* (Apache-2.0). Copyright © 2024 Mihon Open Source Project.
// 将 Android VectorDrawable 转为 SVG，两张透明 WebP 等比缩小。见 third_party_notices.txt。
import 'dart:convert';
import 'dart:io' show zlib;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';

/// 服务、图源和扩展共用。图标旁已有名称，避免读屏重复播报。
class MangaIconFrame extends StatelessWidget {
  const MangaIconFrame({super.key, required this.size, required this.child});

  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(math.min(10.0, size * .28));
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: radius,
            side: BorderSide(color: CampusPalette.of(context).outlineSubtle, width: .75),
          ),
        ),
        child: ClipRSuperellipse(
          borderRadius: radius,
          child: ExcludeSemantics(child: child),
        ),
      ),
    );
  }
}

class MangaTrackerBrandIcon extends StatelessWidget {
  const MangaTrackerBrandIcon(this.provider, {super.key, this.size = 36});

  final MangaTrackerProvider provider;
  final double size;

  @override
  Widget build(BuildContext context) => MangaIconFrame(size: size, child: _logo(provider));
}

class MangaServerBrandIcon extends StatelessWidget {
  const MangaServerBrandIcon(this.kind, {super.key, this.size = 36});

  final MangaRemoteKind kind;
  final double size;

  @override
  Widget build(BuildContext context) => MangaIconFrame(
    size: size,
    child: switch (kind) {
      MangaRemoteKind.suwayomi => _logo(MangaTrackerProvider.suwayomi),
      MangaRemoteKind.komga => _logo(MangaTrackerProvider.komga),
      MangaRemoteKind.kavita => _logo(MangaTrackerProvider.kavita),
      MangaRemoteKind.opds => Center(
        child: CampusIcon(CampusIcons.course, size: size * .6, color: CampusPalette.of(context).onSurfaceVariant),
      ),
    },
  );
}

// 矢量图首层自带品牌底色。两张透明图给圆角留出空间，复用同一份解码输入。
Widget _logo(MangaTrackerProvider provider) => switch (provider) {
  MangaTrackerProvider.aniList => SvgPicture.string(_aniList),
  MangaTrackerProvider.bangumi => SvgPicture.string(_bangumi),
  MangaTrackerProvider.hikka => SvgPicture.string(_hikka),
  MangaTrackerProvider.kavita => SvgPicture.string(_kavita),
  MangaTrackerProvider.kitsu => SvgPicture.string(_kitsu),
  MangaTrackerProvider.komga => SvgPicture.string(_komga),
  MangaTrackerProvider.mangaUpdates => SvgPicture.string(_mangaUpdates),
  MangaTrackerProvider.myAnimeList => SvgPicture.string(_myAnimeList),
  MangaTrackerProvider.shikimori => SvgPicture.string(_shikimori),
  MangaTrackerProvider.suwayomi => SvgPicture.string(_suwayomi),
  MangaTrackerProvider.comick || MangaTrackerProvider.mangaBaka => FractionallySizedBox(
    widthFactor: .84,
    heightFactor: .84,
    child: Image.memory(provider == MangaTrackerProvider.comick ? _comick : _mangaBaka),
  ),
};

// 各 SVG 以 zlib + Base64 无损存放，首次使用时独立解压，保留原始路径、渐变和裁剪。
String _svg(String data) => utf8.decode(zlib.decode(base64Decode(data)));

final _aniList = _svg(
  'eNp1UU1vwyAMve9XIHYFh48EyNT0sNMO7XX3aiElG03aNE2q/vo5bOphU4VseLaf7SdW52lProfYnSsaxvH4kmXzPMOsoR/2mRJCZFhBydT6+bW/VlQQQWSp'
  'FqPkPA79l+ex7fxn33YVHfpLV9P10+q4GwNp2hgr+iwbZbSkCfLhEn1F/eS7vq4pqSu6FUwEbDehvYkbzf7QG7+ch/SD0WBYjo5Erg04JkURlAMTDSjGpQMV'
  'tASFUDJEckkWm1KATbTb1mAJsixIsrHomcUq4gyUP9H/Owm1K5vmsSSpLJM5jglaQXEyoJkgBnLG8TlxmZ+4wDmIcsJ/40Xg2oJ5L8Q9qe/JPCRSaoS7pTDa'
  'ZMF9cL3oLMERlOnYIoxole60+PKD629dHH/M',
);

final _bangumi = _svg(
  'eNq9Vl2P4jYUfe+vsDIvXckxvv6I7WoYafdh+5JRK1X7AyIILG1KEDDDlF/fc03oQgPTSpX6wMVOjo/vuffY8Lh7XYq337v1blp83e83P0wmh8NBHazqt8uJ'
  '0VpPgCjE66o9fOrfpoUWWlAy/CnEbr/tf2vLbrVuf+1X62mx7V/W8+Lpu8d5u9jha9atNj83+69iNZ8WM108PW54hsmzVtpKDh2olCapOy1Pwzq/y2N7LCZP'
  'j5MzDyh5s2b747aZr9r1PhMvqRDL4cGX9WoPLS+7dvvLppm1P62/7NpCvNG0CKQMkv4DQx+UwaI38+0phuSdiglJ7vb9RvSLxa7dQzHr7DflrO/67bR4+PzZ'
  '+pQ4rSsYjWAhfPyUs79O+Y4G8+80+Jw4awhRURg0DE9Zg0kq+P9Bw2Ro8VJwc0ruK1Ledt8/zPQHtkDu9GLVdSAyc9OaRZGn5fala6dF+9qu+/m8GJmBVPKD'
  'GXh4NgPGgc1wRZz3W9KH+8xcj5hkaSulU2OVM5KDAL0g6VUQVsVQx6CcBManjxY7SQ7AwOuStIZDhKsUVTWxc6zMk4YCOGWOZ2we5wgByaoUb6DKC1hdBYDw'
  '2ilraodkYna+dw2SywkOiyKeiRJrqPPKerCwc+uyUpGG9Y3xSlcyx/Oy0+T0VZfQFYOsrDL+bvqn9GqvVVUNSsc1USEIpBSIEyArmTlUVwVmoMOS0qkQ6yoq'
  'Bw48cGM6DJGjVtYdn51WLkhCR1LqKLKgkqyqQo1cUjVIPT6fhHtYPzbABskhE2pZ5jEHtCGi9TSCfENQ5ZR2Ut+GZKqaKuwz1O32ZjmODPqwWLxj+8FNtzSQ'
  '/CcJdKGyjqQ0jJP56usKovroDhpWnb2SUXfYTnJLXhVv6iX5jtzTeTTvnEecCeckDG4bA9WSw9kFsIZg73Ql2o665KRHsJIPrNBnUHkblclKZjs+k/MqOrgs'
  'KR1GSC2c8lXHNwQFuGD8vmRANmbwYIHr4x2WGgFtMBZOvk+Ur2ugNG4mUceknJcJrfF1pbnWeXyRNvHV9Z/Txm70ftqEeyXcJyLn+KrC746/JqJc70DgMlRz'
  'gZJMji8qExTzsr3/vqD8awU0WD6AfMptur2/oeOzUQ67o1rj6pt8f2Af35247lFd7ncbc8orb5nTHy7aiCv0YnZrmfHAIJF8KCZLDvjv9PQnICoziA==',
);

final _hikka = _svg(
  'eNqNk92OmzAQhe/7FJb3ppXM4B8wdhVykVZtL1r1otoHiIKT0HpxBCRk9+k7dlCrJFupSAYD35xzZgSL4bQj5yffDTXdj+PhfZ5P0wSTgtDvcsk5z5Gg5NS6'
  'aRXONeWEE2FlXJQMYx9+ucy3nfsZ2q6mfTh2DV2+WTRuO+Alvln3n/t107puJG1T0x2nZDc/eOzaEY2Pg+t/HNYb9717HBwlZ1FTVYESlDzjtuBgSnwqayq0'
  'BoPGz3GvFBhNl4thDAcSttvBjZgvpgqHbBN86Gv68FFb8ami+S0G0v4fKW4wKfWH1Spi+XV32G4+t31Yj3uybb1HnqeDptusP3pXU3dyXWgaSnAc3zjjexzm'
  'CdcX/oK6V+XH3r992PF3V/Vd6F5cH1L9U6mAa6YkcEl8JgUYhqeqWhsoLYsnghZxAVdESBDWywIkkwpscUMJpIRMFGoVUGgmSxDqFTFhElZ5idbJU5k7TKRY'
  'GVrraKo0i6rcIqiR07NpFJIkBvQxlXk1W1ITYsZQWLEsdbpRUAiWKQxAcMsyA8YmUySwRpapFxnNFVR6g2hRpIKKzHsDVmDJhTcxq71kLf4xyD/CEjTW40XZ'
  'OzJBJI7UZ3NjBeJ3Q//LfdU4bsOUAHs9pIvYPKX0lcQfc/kbvJnu0Q==',
);

final _kavita = _svg(
  'eNqtVU1z2jAQvfdXaNyrJfT90Qk59JQDuXLvOCamdSFDiMnw6/vWsp0QoOmhw2At2n2rt2+15ua5e2Svv9vN87xo9vunb7PZ4XAQByO2u8eZllLOEFGwbl0f'
  'vm9f54Vkkqmk6Vuw5/1u+6vm7XpT/9yuN/Nit33ZPBS3X26efuwbtlq37bz4alPlkin6n3z30tbzYrPdHOvdtmAP8+JelrJBug7fO3ksZh/gq5o+1+HWC1da'
  'I2JlrTClZOMSSyMUkyKW759a2EYJ20qguBK6kiKR4dlkEJ5bxFnbJWBabsBR6IYHoVvukUUKVXGNFEjDuBG6VMIwgPpDG04nUHZKaBBJa6JAQ1Zk3Pdrw6Pw'
  'CES6kuMExrUmFvh9LoTV9iHo60KYJHzpQKHxInUhidCCN6VtlK00iYITiKsUgdleC9OB36CHz2RJJOLPJkMTOzwaSK2W4wmVEgFVBwbJKFO/wtdFSSXLXhOI'
  'Mxk5LpJBApp3hu1JmYabgD72MoEP4w4ALJC9RALSG+2jcFMa2ia1TZZVIjqr68gTSuyGRXSlsjY3gOIs6REo1JGFBlih0IAwyK8sySCphZqqULkb5Jksk9vq'
  'qbTxwA+WEW7pQKIa9ulyDQapwM1Zc2td+7r6h1ve4GE6qHNnIctS6dTqlEmjz6j5/3QaWi4tzQDvz0N2P4xDuD4OdhwHdXkc1Nk42HEcsu9tID4fB5ce1Cpc'
  'Vwz6u9JBE4U3C90tdSFJ7eq4kteTKGmglkIC2xi0rtMi4JbCOt47qvzUtch7YK2OExZ1jwHxA/a9a8CihWnCSpR/5dwT14CVjvwZm3CTLx974snIFIQdgdEP'
  'BS2UcbhCMZ2g39wxon0x5QxxIh3iUNSIVyf4N3fGqwE/CebTec3nfbN1qFef9c2rCxpklzOnVTp/9ahPrkiweNn0pGn6iPQdbV1O9DfOORFRHhLFRd6y1Jze'
  '7Fmr/sVG4jmfI9xAm/6rb/8APRDeaQ==',
);

final _kitsu = _svg(
  'eNqVVsty3DYQvOcrUMwVhDB4M+V1lXPKQf4IFrW2lFC71sOSS1+f7gG5inPzASIXHMyjp6ehD08vX82P+/X0dBhun5+//XF19fr66l6jOz9+vQre+ytYDObl'
  '7vj65/nHYfDGG5kC12Cenh/P/xzH9e50/Pt8dzoMj+fvp5vh428fvs3Pt+bL3boeht+jhBJl0J/j4/f1eBiOL8fT+eZmMDeH4bO3/hbuXrD+8m/D1f+Of6k5'
  'xOmn46fz6e34eNbj9yLRZnHRrGNwwXoXzJj0JZtRXObOnCebJ4NIWKPQOl1Pweb6IsHldYSNlejqLN6KV0OxY3bJVCe2mKInxYxRHbbr5u0ks7TJYu32khgz'
  '02FyDb/dpD/51hYN4pETHTC1ZoWmiMzAE1xN7zlOgBgns8m256O1JBcXr+dRg0XqhjUHxBEtOLiEZzERX72La+jB8yxSLdaWaRBURhymledHMRF/FqaXmJRJ'
  '8BNdWDVl5O67vz0JQMxzifV1E+ELbehXUwtEFUHnkmxJe13AGJDqN5ZfeSx1QLybbJinZqf2bh1NQ8lwmax6Zlqtv2QXHrwFFV2xNKRHOgqaR1tQHbwENoJp'
  'JTSSWaPiQs/pP4kJnKFzxZVFOmIT4lY7AlevGwAV3ECL/N7tEJRg5ZOEbLG2bYnNNDqKDMtOlP6S8MInQcHCswClxLqFWM/Ntp1IRImJ1GJq2fsfMgwlmATg'
  'w45QQcH5Uym2lG2rgTZGIjiPqmS3AwxmAiCpmlQ3jwGZhLRol5RRZFJUDkWj6AGGtLVXaRx6ORnWFVaEp9M7riQQqqEzhdv3uulIG1DVL0jG1ikgjRYgNPLC'
  'mbxGMnGLQGACGwbrRRumLbEjcEE1E6itH+OcQIydXcwL3wJ3sN+r1EkMgrEZ2SMkr6Rt9JLn1Gy60K0qtdpPII2BwZuTddwyxxRob+tcJlsuE0vYuXs/SgUm'
  'jS0NzYbduxROKSi/ioqUOH0+iPIBDVWg6wxJae8yAC+AOtqYTNwrQp7BAv+lD5hG1V6N9DUycMZ4pIss4UMmZ1LYZCwqtCjll+X2c+V4gft12cQ1UguoGoHq'
  'OIHK+boUzqSfo8ffdwqi6ISDXitHjeQzk8YD45XRQP/O68CJJegFX+PDJi/B6A5+5Tlibi4EB7yVmUBnuwSCWhsqmZP2sMVhQMv0iUOfwU59KMIqWgZ3RecP'
  'eC5U/EQVso2DRUXtFwhOFh0Lio8Esm9tKlAkfbX79HMsuooGzScTQFMcHbD9XTVVtWaqXC8osJxoi0SDtXeeYjnGRDmJNsVL8dQRQHbdwJRKXqiIoTUwbwQt'
  'q8xv8tyUJGxX5ASG7ZJC9+4FxArQLo4SL4GmygVNVsVim+P2ZKLA6JbsW/VSi52AlztAd7zKHuCPen0ShxlslF0vPRsV9aLhjOtNgzZKlwuwnFcTHm+fEzm9'
  '9BsOoMCONxUk7MHvMSFgnTGhXxF8kFudZKPMUNNa9rmo/IACb6kjGPNQLpcB3nQy+N/Px38BP8TdeA==',
);

final _komga = _svg(
  'eNqtVsluIzcQvc9XED2XBCBL3JeB5ENOOWiA/MJEatnK9EiOvGigr88rsmW34QXjwAe1muziq6pXj0XOb+4vxc8fw+5m0V3d3l5/mc2OxyMdHe0PlzOrtZ7B'
  'ohP32/74x/7notNCC1Ms/zpxc3vYf+/VsN31/+y3u0V32N/t1t3Fp/m639zgbzVsr//6dnsltutFt9LdxfyaRxh8VZq0kfU5mGKoZKkHLdvrsn1tg1M3u5jP'
  'zlBAnY3oFWuzHYZF91nr0K9dV4fqcDf0i66/73f79bqr7rTUV4j5Hr8/NSN+ml8KxlSMsujuDsNvn1f69+4Zrg9l8zqutY6ik8YF/H3LWeYskqYcJXiSqhTK'
  'ReREJg/KGTZtfwI2RapAJQhlMxkM8GetsJaw0BpyGV8w8OfRuD6QLUJ5srEuKUbgGaWxlFAXTwhC2UAhV6gk8XReMAQHRL4Ij5iLrM9/EYeTgbIX9c0YxFXp'
  'eRcLJlQWbHpkwRdK5ZGFyCxY8xoLubIwpjSy4P83DcsWiQwFWMMbNCQr6xM0INiRBrwxDfHdNJjsZYlj/jGQ/pj8l6gm9JE8RTv8SvYlSuQfysdlvtlo58KT'
  'zHf73ak/7GvmP+DRJcpi4ACChK/ihEV4SSrDuEJBbUZiKgZhI/kkPXknlKlhJ2Zg8qoeTJJ4WGgw/QRy6mwcqHHUDJtdBVDN9QisqvPqUI0ep4NHozQGrloA'
  'E9jTM5JW6Jfm79dJMiHw5jTGsY/h3TkuR5bfIJkrLbEZM3AMf8jY1MJqKE86cklEVowhnVg88NlS5IhQekfBIJRiYZvy6QUVrDc+vakCE4FokNykEfmq7XOH'
  'mmpWTdX8MZJvfsf+10pa3baFbV0DbHjNa+ss03c1MZosVRPM09ccKt/wFpPgGIxn+oTRkWKsH5IwqHPAwHkK0BwOjAAJIU4DyXuPEwAjjUl840aBFtLm0UZM'
  'lWlbklB6e0YLiQtX/VgZIzkn4N5n0lm0qHiSm5D3o3HMABtRfCIdRvhYs4ZTnrTnWJr1GGaDaRm8IIt+hYvCG7r3kaksibsglMECU6a2xFrYTC6IKj7JStS8'
  'mQvcokmSrTvAsy5IR7QoZKkAB5liZets6rkOIq4SUH2wA7LhStSmCtTC7jJ7QJElvGB5Pa5bD8Yu4lfYtjMc7VNUHOwID1NTmzpIgbq4Z8I2eoFTBrWiwqGA'
  'UjbmXsF7CouRHOdTfHXNu01z0Tik8Bjmk3P7cbc80ftkI7y0OTcvl6Dd0urxpR/ubMftmq89ABxrZCKVJIOnlFAjpBWkc6wmy+6k07y5OD4joaY4cKeMufbF'
  'EIZUN137gBnHRtYucf5CZsnyJa9NK56HuXHc7nIaQFWq+emx4cwu+YFb58V/WGhdKQ==',
);

final _mangaUpdates = _svg(
  'eNp1VE1z0zAQvfMrNOYqK9rVl8U0nSmnXrhyN43bBIxdp2nS6a/nrRwHaOEgW17tx3tvV756Oj6ol5/98LSutofD46fV6nQ6mZMz4/5hxdbaFTwqddx1p8/j'
  'y7qyyirKLKtST4f9+KOr+93QfR93w7raj8/Dprr+cPXYHrbqftf36+pj5ta2m6p81vvnvltX3bEbxg1sm3X1xWq7Rboj1q19rVZvwu++bWLX/BU+jMNrtx/n'
  'cO9N0pS3ZNnEGw4mankopFWkKTklHsdy3L49rrFPSh634vU+PCvyybiv/zwVI5R4B/n+vrmj8H/IFL3xmrwzPFntkKS2JuhkQsusmS/gDKk01YQzp2pvnA6G'
  'W2JNF5dkvOKpDnCxqm7wqp3xLVvNdvFxppGjqIkahaXlhBTSO11TNKlHiQg/OLZkg8YqsVYgIFZ8dIhJYS3BUoqjcb2k1xnaEqMPnJZIQFWUcEYpYBOWQAcn'
  '8AbjpLFBdvj4WYMGFi+WDEsAFkD5LQYrZ2gSSHCLqhZUzriW0ZRLQ5N0jUBzqZd1DYlQKy0u3mTB34ASGC1+UhRyur7ojV2YZoWyuAc0rKZsghCAKYkpXkyl'
  'e41AAr0gYliIYS9iCD9GC9DuqIradObOwhTN1UkaEmdmScSVLDIlC+w5IiIJwhLaJQFAFSVC5gc853cyUhgUWTHiyozMTIIKRlKBfR/PuzQ5SZONw2FT/Hn2'
  'T2DuypBgvpRgLanPhps/dQ9BOZLBI8202ASYn8Qd4bHkhklYWiWCWpNbwriFcwCwwJ4nKvQdKnokEQHkC9z8LJYFJrkbZeOlakLZRGe1yaJKQpenJJAxvV7h'
  '0sh8Y6aixUjisThDU9zjiKJOhpbAGOJi7ooEvkgW54tWdHKqKeq3nDXn5T/BRbNmYkAXtl4aq+g8qtIvjEYh0sywkbTHhoUgVEMuymdI4hl4kuaCSqM8ztAJ'
  'SVK+ZSOW8t+R//P1L1SqONc=',
);

final _myAnimeList = _svg(
  'eNpdUUFygzAMvPcVHvdqC8tGGDohh556II/INBBoXcgAMZm8vnLTS3vQWGvtaiV7t8SzuH2Fcallv66Xlyzbtg02B9N8zqwxJmOGFHFot9fpVksjjMDKppBi'
  'Wefps9VhGNuPaRhrOU/X8ST3T7vLce1FN4RQy2fbkT0yO0E9X0Nbyza243Q6SXGq5cEo03O7yPFm7jL7J++67o92nMZ7O08PLeYIuSoQsMccypiXYHtrwAft'
  'uICOC9pZwPsBbaUKrvQa3bsmsMoIbR1QOh1CoVhnj1QpqgTPxEFQCDKQB7TcTFeLJqW90F5p5uYNIlsYhCoYwCTPeyzAN+gMlMoTlGxWAEV0QSMB65i4WPZK'
  'MBdYpr5IPaOCR/QKrQVqOCkeG4W0gmJe2VDJWbqmyAsT4182JyVBsvjh8oDouKsHjM6Dezxp+sf9N+UtfTI=',
);

final _shikimori = _svg(
  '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'
  'PbNE',
);

final _suwayomi = _svg(
  'eNp1VNtS20AMfe9XaNzXXWXvlw5hpn3qA/2IjG0g7WKTEBKGr68kB4ZCGY/3Yq2OpHO0vng43sDTXZse1t3t4XD/bbU6nU548jjvb1bOGLOiEx0ct+Ppx/y0'
  '7gwYsNXx28HDYT//GXXbTuPveTutu/38OA3d5ZeL+83hFq63ra27rz4OYYidbPX+sY3rbjyO0zwMHQzr7pdR5pbgjvT+NM/d6p273dAzfO5ek6rpTqeCKSiz'
  'WWYZwSgLVlmf0RX4n0m/2D5EvR74+SfqNE/P436WqHcxMFYOWAo0lzEkpQ362EcsVhk4TxmrUxYDlWAwJiUjBScSlSMnOmd35Bj9stUOXVUBnWtaIBigpwOl'
  'EIzz8HbJI7kV1wxmZdCWPqCJijEocg4qYi1gLZqqKnrfHCfNgXb0LUliICgebW5avAPGsiPszHZDKXmMjtDJLu6SIuiEqSqd0QTQ7KLEe6cZ/Zwfl0HRau21'
  'JdesKJOa4d2GKoy8SW5DBk908XjmiDCqX1Jowi+Hr3X3kgkpyTXyufA9JeZGRkgZbSIIo3LBAIWS81cxEZqS9ZlTA6+zVCw7FiQvgWDRRrT42JrXlZ/Pm8SG'
  'hF66JHrqElJK5CI6hH3Ko4CuSIoVOkcpVNJQedpkWIhcmoLVIYn4SKR2pWU+Ey2cvAjAcralg6Q3+lfGrIW366UmBmwRk5TnSs9anhWlNq18OxJnYj06coyY'
  'ryx9yVkVih0bXSGPdSdhuT845cKdEimytIeB13kBZ9uVNYnRM/Ebmiexy2LoF3e+EnJzDLeqtcI6/4Uu/wI89Q+T',
);

final _comick = base64Decode(
  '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',
);

final _mangaBaka = base64Decode(
  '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',
);
