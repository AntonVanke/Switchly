package com.antonvanke.switchly;
import java.nio.charset.StandardCharsets;
public class FrameRunner {
 public static void main(String[] args) throws Exception {
   String input = new String(System.in.readAllBytes(), StandardCharsets.UTF_8);
   for(byte[] frame:S3Frames.encode(input, System.currentTimeMillis())) {
     System.out.write(frame);
     System.out.write(10);
   }
   System.out.flush();
 }
}
