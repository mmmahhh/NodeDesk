# 测试样本

| 文件 | 来源 | 抓取 | 说明 |
|---|---|---|---|
| home.html | https://www.nodeseek.com/ | 2026-12-15，未登录 | 保留 1 条置顶 + 2 条普通、分页条；temp-script 去掉了 rotateTopics 后重新编码，其余原样 |
| post-multipage.html | https://www.nodeseek.com/post-1130443-2 | 2026-12-15，未登录 | 第 2/3 页，保留 11–14 楼；postData.comments 同步裁剪到这 4 层后重新编码 |

其余 `*.html` 为手写边界样本，见实施方案 Task 2。
未登录页面不含个人信息；公开用户名和帖子内容原样保留。
版块页结构与首页相同，未单独抓取（shortcut：如版块页结构出现差异，再补 category-*.html）。
