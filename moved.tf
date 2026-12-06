# Boxes became optional (count): keep the existing ones where they are in state.
moved {
  from = aws_instance.kalione
  to   = aws_instance.kalione[0]
}

moved {
  from = aws_instance.scoring
  to   = aws_instance.scoring[0]
}

moved {
  from = aws_instance.caldera
  to   = aws_instance.caldera[0]
}

moved {
  from = aws_instance.blue_windows_ad
  to   = aws_instance.blue_windows_ad[0]
}

moved {
  from = aws_instance.blue_windows_db
  to   = aws_instance.blue_windows_db[0]
}

moved {
  from = aws_instance.windows-server-1
  to   = aws_instance.windows-server-1[0]
}

moved {
  from = aws_instance.windows-server-2
  to   = aws_instance.windows-server-2[0]
}

moved {
  from = aws_eip.scoring
  to   = aws_eip.scoring[0]
}

