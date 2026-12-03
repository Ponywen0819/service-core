// 入口頁列出的服務。gateway 接上新服務時（README「接上 gateway」），這裡也加一筆。
export interface Service {
  /** 顯示名稱 */
  name: string
  /** 對外網址的 hostname（經 Cloudflare Access） */
  host: string
  /** 一句話說明 */
  description: string
}

export const SERVICES: Service[] = [
  {
    name: '晨報',
    host: 'newsletter.ponygames.net',
    description: '每天自動蒐集、整理的 AI／研究論文與科技產業新聞報告',
  },
  {
    name: '車輛紀錄',
    host: 'car-record.ponygames.net',
    description: '車輛的保養維修、加油與費用紀錄，到期提醒',
  },
]
